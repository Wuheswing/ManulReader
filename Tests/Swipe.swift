import XCTest
import UIKit
final class ShelfTests:XCTestCase {
    @MainActor func testContinueActions() {
        let app=XCUIApplication()
        app.launch()
        let menu=app.buttons.matching(identifier:"recentMenu").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout:40))
        menu.tap()
        let details=app.buttons["详情"]
        XCTAssertTrue(details.waitForExistence(timeout:12))
        let shot=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        shot.name="Continue menu";shot.lifetime = .keepAlways;add(shot)
        details.tap()
        XCTAssertTrue(app.buttons["查看分卷目录"].waitForExistence(timeout:12))
        app.buttons["关闭"].tap()
        app.terminate()
    }
    @MainActor func testReading() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(5)
        let shot=XCUIScreen.main.screenshot()
        let a=XCTAttachment(screenshot:shot)
        a.name="Library";a.lifetime = .keepAlways;add(a)
        try shot.pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("Mochi-Library.png"))
        XCTAssertTrue(app.buttons["shelfStyles"].waitForExistence(timeout:30))
        app.swipeUp()
        app.swipeDown()
        app.terminate()
        let host="http://127.0.0.1:18772"
        app.launchEnvironment["TEST_PDF"]=host+"/comic.pdf"
        app.launchEnvironment["TEST_SIZE"]=try String(contentsOf:URL(string:host+"/size")!,encoding:.utf8)
        app.launchArguments=["-repair","2","-rtl","YES","-split","YES"]
        app.launch()
        let label=app.staticTexts["pagination"]
        XCTAssertTrue(label.waitForExistence(timeout:40),app.debugDescription)
        func check(_ expected:String,_ channels:[Bool],_ position:Double=0.5) {
            let limit=Date().addingTimeInterval(100)
            var bytes=[UInt8](repeating:0,count:4)
            while Date()<limit {
                let shot=XCUIScreen.main.screenshot().image
                let format=UIGraphicsImageRendererFormat()
                format.scale=1
                let size=CGSize(width:688,height:516)
                let upright=UIGraphicsImageRenderer(size:size,format:format).image { context in
                    if shot.size.width<shot.size.height {
                        context.cgContext.translateBy(x:0,y:size.height)
                        context.cgContext.rotate(by: -.pi/2)
                        shot.draw(in:CGRect(x:0,y:0,width:size.height,height:size.width))
                    } else {shot.draw(in:CGRect(origin:.zero,size:size))}
                }
                if label.label.contains(expected),let img=upright.cgImage {
                    let part=img.cropping(to:CGRect(x:Int(Double(img.width)*position),y:img.height*2/5,width:4,height:4))!
                    bytes.withUnsafeMutableBytes { buffer in
                        let c=CGContext(data:buffer.baseAddress,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
                        c.draw(part,in:CGRect(x:0,y:0,width:1,height:1))
                    }
                    if (0..<3).allSatisfy({channels[$0] ? bytes[$0]>180:bytes[$0]<65}) {
                        print("PASS rendered \(label.label) \(bytes)");return
                    }
                }
                Thread.sleep(forTimeInterval:0.4)
            }
            let failure=XCTAttachment(screenshot:XCUIScreen.main.screenshot());failure.lifetime = .keepAlways;add(failure)
            XCTFail("Expected \(expected) actual \(label.label) \(bytes) \(app.debugDescription.prefix(1800))")
        }
        func swipe(_ start:CGFloat,_ end:CGFloat) {
            let p=app.coordinate(withNormalizedOffset:CGVector(dx:start,dy:0.45))
            p.press(forDuration:0.1,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:end,dy:0.45)))
        }
        check("1–2 / 5",[true,false,false],0.74)
        check("1–2 / 5",[true,false,true],0.26)
        XCTAssertTrue(app.buttons["translate"].exists)
        let first=XCTAttachment(screenshot:XCUIScreen.main.screenshot());first.name="First";first.lifetime = .keepAlways;add(first)
        swipe(0.3,0.7)
        check("3 / 5",[true,false,false])
        app.buttons["next"].tap()
        check("4 / 5",[false,true,false],0.73)
        check("4 / 5",[false,false,true],0.27)
        let center=app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.54))
        let close=app.buttons["closeReader"]
        let optionsButton=app.buttons["options"]
        let done=app.buttons["optionsDone"]
        for _ in 0..<2 {
            center.tap()
            let hidden=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:close)
            XCTAssertEqual(XCTWaiter.wait(for:[hidden],timeout:8),.completed)
            center.tap()
            XCTAssertTrue(close.waitForExistence(timeout:10))
            XCTAssertTrue(optionsButton.waitForExistence(timeout:10))
            // The edge of the visible button must work as well as its glyph.
            optionsButton.coordinate(withNormalizedOffset:CGVector(dx:0.18,dy:0.5)).tap()
            XCTAssertTrue(done.waitForExistence(timeout:15))
            done.tap()
            XCTAssertTrue(close.waitForExistence(timeout:10))
        }
        print("PASS repeated toolbar reveal and settings")
        app.buttons["expandTools"].tap()
        XCTAssertTrue(app.buttons["layoutMenu"].waitForExistence(timeout:15))
        app.buttons["layoutMenu"].tap()
        app.buttons["单页"].tap()
        check("右半页",[false,true,false])
        swipe(0.3,0.7)
        check("左半页",[false,false,true])
        app.buttons["next"].tap()
        check("5 / 5",[true,false,true])
        swipe(0.7,0.3)
        check("左半页",[false,false,true])
        app.buttons["previous"].tap()
        check("右半页",[false,true,false])
        optionsButton.tap()
        XCTAssertTrue(done.waitForExistence(timeout:20))
        let options=XCTAttachment(screenshot:XCUIScreen.main.screenshot());options.name="Options";options.lifetime = .keepAlways;add(options)
        let fit=app.buttons["适宽"]
        if !fit.isHittable { app.swipeUp() }
        fit.tap()
        done.tap()
        check("右半页",[false,true,false])
        swipe(0.3,0.7)
        check("左半页",[false,false,true])
        close.coordinate(withNormalizedOffset:CGVector(dx:0.22,dy:0.28)).tap()
        XCTAssertTrue(app.buttons["shelfStyles"].waitForExistence(timeout:20))
        print("PASS return to library")
    }
}
