import Foundation
import CoreGraphics

@main
struct LayoutTests {
    static func main() {
        for count in 1...100 {
            for solo in [false,true] {
                for index in 0..<count {
                    let mate=PageGeometry.partner(of:index,total:count,soloCover:solo)
                    if let mate {
                        precondition(abs(mate-index)==1)
                        precondition(PageGeometry.partner(of:mate,total:count,soloCover:solo)==index)
                        precondition((0..<count).contains(mate))
                    } else {
                        precondition((index==0 && solo) || index==count-1)
                    }
                }
            }
        }
        for pages in [1,2,5,15,47,200,1001] {
            for count in 1...min(22,pages) {
                for i in 0..<count {
                    let page=PageGeometry.slot(i,total:count,cells:pages)
                    precondition(page>=0 && page<pages)
                    precondition(PageGeometry.slot(page,total:pages,cells:count)==i)
                }
            }
        }
        print("PASS thumbnail seek")
        for viewport in [CGSize(width:1040,height:720),CGSize(width:1180,height:820),CGSize(width:820,height:1180),CGSize(width:320,height:600),CGSize(width:800,height:639)] {
            for ratio in [CGFloat(0.4),0.7,1,1.26,1.35,1.6,2.1] {
                for gap in [CGFloat(0),12,32] {
                    let size=PageGeometry.adaptiveSize(viewport:viewport,ratio:ratio,gap:gap)
                    precondition(size.width<=viewport.width && size.height<=viewport.height)
                    precondition(size.width==viewport.width || size.height==viewport.height)
                    precondition(abs((size.width-gap)/size.height-ratio)<0.00001)
                    let x=(viewport.width-size.width)/2,y=(viewport.height-size.height)/2
                    precondition(x>=0 && y>=0 && x+size.width<=viewport.width+0.001 && y+size.height<=viewport.height+0.001)
                }
            }
        }
        print("PASS complete uncropped single and facing pages on landscape, portrait and split view")
        let white=[UInt8](repeating:255,count:400*500*4)
        let full=CGRect(x:0,y:0,width:400,height:500)
        func bounds(_ pixels:[UInt8])->CGRect {
            PageGeometry.content(pixels,width:400,height:500,strideBytes:1600)
        }
        precondition(bounds(white)==full)
        var page=white
        for y in 40..<470 {
            for x in 35..<385 { page[4*(400*y+x)]=0 }
        }
        let rect=bounds(page)
        precondition(rect.contains(CGRect(x:35,y:40,width:350,height:430)))
        precondition(rect.width<370 && rect.height<450)
        precondition(bounds([UInt8](repeating:0,count:white.count))==full)
        print("PASS spread pairing, white margins, full bleed and blank pages")
    }
}
