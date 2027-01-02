import Foundation
import CoreGraphics

enum PageGeometry {
    static func slot(_ index:Int,total:Int,cells:Int)->Int {
        guard total>1,cells>1 else {return 0}
        let fraction=Double(max(0,min(index,total-1)))/Double(total-1)
        return Int((fraction*Double(cells-1)).rounded())
    }
    // Fit the complete trimmed scan (or pair) into the window. The gutter
    // occupies points in the viewport and must not be scaled with the scans.
    static func adaptiveSize(viewport:CGSize,ratio:CGFloat,gap:CGFloat)->CGSize {
        guard viewport.width>gap,viewport.height>0,ratio.isFinite,ratio>0 else {return .zero}
        let width=viewport.width-gap
        if width/ratio<=viewport.height {
            return CGSize(width:viewport.width,height:width/ratio)
        }
        return CGSize(width:min(viewport.width,viewport.height*ratio+gap),height:viewport.height)
    }

    // Fixed PDF page pairs keep back, forward, seeking and rotation reversible.
    static func partner(of index:Int,total:Int,soloCover:Bool)->Int? {
        let offset=soloCover ? 1:0
        guard index>=offset,index<total else {return nil}
        let other=index+((index-offset).isMultiple(of:2) ? 1:-1)
        return other<total ? other:nil
    }

    // RGBA bitmap coordinates, with the origin at the top left. Sample a sparse
    // grid before the CNN so that ringing cannot turn a white margin into ink.
    static func content(_ pixels:UnsafePointer<UInt8>,width:Int,height:Int,strideBytes:Int)->CGRect {
        let full=CGRect(x:0,y:0,width:width,height:height)
        guard width>=48,height>=48,strideBytes>=width*4 else {return full}
        let dx=max(1,width/700),dy=max(1,height/700)
        var left=width,right=0,top=height,bottom=0
        var columns=[Int](repeating:0,count:width)
        for y in stride(from:0,to:height,by:dy) {
            let row=pixels.advanced(by:y*strideBytes)
            var ink=0
            for x in stride(from:0,to:width,by:dx) {
                let i=x*4
                if min(row[i],row[i+1],row[i+2])<230 {
                    columns[x]+=1
                    ink+=1
                }
            }
            if ink>=2 {top=min(y,top);bottom=y}
        }
        for x in stride(from:0,to:width,by:dx) where columns[x]>=2 {
            left=min(left,x);right=x
        }
        guard right-left>width/4,bottom-top>height/4 else {return full}
        let pad=max(3,min(width,height)/120)
        let x0=min(width/5,max(0,left-pad-dx)),x1=max(width-width/5,min(width,right+pad+dx+1))
        let y0=min(height/5,max(0,top-pad-dy)),y1=max(height-height/5,min(height,bottom+pad+dy+1))
        return CGRect(x:x0,y:y0,width:x1-x0,height:y1-y0)
    }
}
