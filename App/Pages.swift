import UIKit

struct PageFrame {
    let id=UUID()
    let first:Int
    let last:Int
    let total:Int
    let half:Int
    let divided:Bool
    let images:[UIImage] // In reading order, regardless of physical position.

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

    static func read(book:PDFBook,index:Int,half:Int,quality:Int,layout:LayoutRequest) async throws -> Self {
        let current=try await book.render(index,quality:quality)
        try Task.checkCancellation()
        let divided = !layout.facing && layout.split && current.seam != nil
        let side:Bool?=divided ? (half==0)==layout.rtl:nil
        let image=crop(current,trim:layout.trim,right:side,overlap:layout.overlap)
        if layout.facing,current.image.size.width<current.image.size.height,
           let other=PageGeometry.partner(of:index,total:current.total,soloCover:layout.soloCover) {
            let adjacent=try await book.render(other,quality:quality)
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
