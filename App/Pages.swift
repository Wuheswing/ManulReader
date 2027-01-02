import UIKit

struct PageFrame {
    let id=UUID()
    let first:Int
    let last:Int
    let total:Int
    let half:Int
    let divided:Bool
    var images:[UIImage] // In reading order, regardless of physical position.

    var isSpread:Bool { images.count==2 || (!divided && (images.first.map{$0.size.width>$0.size.height} ?? false)) }

    static func crop(_ page:Rendered,trim:Bool,right:Bool?,overlap:Double)->UIImage {
        guard let bitmap=page.image.cgImage else {return page.image}
        let full=CGRect(x:0,y:0,width:bitmap.width,height:bitmap.height)
        var box=trim ? page.content ?? full:full
        if let right,let seam=page.seam {
            let mid=(seam*full.width).rounded()
            let extra=(full.width*CGFloat(overlap/100)).rounded()
            let side=CGRect(x:right ? mid-extra:0,y:0,width:(right ? full.width-mid:mid)+extra,height:full.height)
            box=box.intersection(side)
            if box.isEmpty || box.isNull {box=side}
        }
        guard box != full,let cropped=bitmap.cropping(to:box.integral) else {return page.image}
        return UIImage(cgImage:cropped)
    }

    static func read(book:PDFBook,index:Int,half:Int,layout:LayoutRequest) async throws -> Self {
        let current=try await book.render(index)
        try Task.checkCancellation()
        let divided = !layout.facing && layout.split && current.seam != nil
        let side:Bool?=divided ? (half==0)==layout.rtl:nil
        let image=crop(current,trim:layout.trim,right:side,overlap:layout.overlap)
        if layout.facing,current.image.size.width<current.image.size.height,
           let other=PageGeometry.partner(of:index,total:current.total,soloCover:layout.soloCover) {
            let adjacent=try await book.render(other)
            try Task.checkCancellation()
            if adjacent.image.size.width<adjacent.image.size.height {
                let mate=crop(adjacent,trim:layout.trim,right:nil,overlap:0)
                return Self(first:min(index,other),last:max(index,other),total:current.total,
                            half:0,divided:false,images:index<other ? [image,mate]:[mate,image])
            }
        }
        return Self(first:index,last:index,total:current.total,half:divided ? half:0,divided:divided,images:[image])
    }
}

struct LayoutRequest:Equatable {
    let facing:Bool
    let soloCover:Bool
    let split:Bool
    let rtl:Bool
    let trim:Bool
    let overlap:Double
}

// Neural inference runs separately from the serial PDF provider. A slow
// enhancement must not hold the document lock for the next swipe.
private actor InkProcessor {
    static let shared=InkProcessor()
    func improve(_ input:PageFrame,mode:Int) throws -> PageFrame {
        var result=input
        for i in input.images.indices {
            try Task.checkCancellation()
            result.images[i]=try autoreleasepool {
                guard let raw=input.images[i].cgImage else {throw Issue("图像不可用")}
                let factor=mode>1 ? 2:1
                // Cap the working set even for a two-page scan on older iPads.
                let area=Double(raw.width)*Double(raw.height)
                let scale=mode>1 ? min(1,sqrt(3_500_000/area)):1
                let w=max(1,Int(Double(raw.width)*scale)),h=max(1,Int(Double(raw.height)*scale))
                let source=try PDFBook.bitmap(CGSize(width:w,height:h))
                source.interpolationQuality = .high
                source.draw(raw,in:CGRect(x:0,y:0,width:w,height:h))
                let dest=try PDFBook.bitmap(CGSize(width:w*factor,height:h*factor))
                guard let src=source.data,let dst=dest.data,
                      repairInk(src.assumingMemoryBound(to:UInt8.self),dst.assumingMemoryBound(to:UInt8.self),
                                Int32(w),Int32(h),Int32(mode))==1,let image=dest.makeImage() else {
                    throw Issue("内存不足，已保留原图")
                }
                return UIImage(cgImage:image)
            }
        }
        try Task.checkCancellation()
        return result
    }
}

// A job can be promoted from speculative prefetch to visible work. Both
// paths share the same PDF reads and the same optional high-resolution pass.
@MainActor final class PageJob {
    let index:Int
    let half:Int
    let layout:LayoutRequest
    let mode:Int
    let raw:Task<PageFrame,Error>
    private(set) var refined:Task<PageFrame,Error>?
    private(set) var ready:PageFrame?

    init(book:PDFBook,index:Int,half:Int,layout:LayoutRequest,mode:Int,speculative:Bool) {
        self.index=index;self.half=half;self.layout=layout;self.mode=mode
        let priority:TaskPriority=speculative ? .utility:.userInitiated
        raw=Task(priority:priority) {
            var target=index
            if index<0 {target=try await book.render(0,cover:true).total-1}
            return try await PageFrame.read(book:book,index:target,half:half,layout:layout)
        }
        if mode>0 {
            let base=raw
            refined=Task(priority:priority) { [weak self] in
                let original=try await base.value
                try Task.checkCancellation()
                let frame=try await InkProcessor.shared.improve(original,mode:mode)
                self?.ready=frame
                return frame
            }
        }
    }
    func matches(_ n:Int,_ part:Int,_ request:LayoutRequest,_ repair:Int)->Bool {
        index==n && half==part && request==layout && repair==mode
    }
    func cancel(){raw.cancel();refined?.cancel()}
}
