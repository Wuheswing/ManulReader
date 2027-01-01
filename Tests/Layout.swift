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
