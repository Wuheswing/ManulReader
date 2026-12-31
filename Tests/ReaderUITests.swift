import XCTest
import UIKit

final class ReaderUITests: XCTestCase {
    @MainActor
    func testSwipePDF() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let counter = app.staticTexts["reader.page"]
        XCTAssertTrue(counter.waitForExistence(timeout: 45))
        func check(_ number: Int, channel: Int) {
            let deadline = Date().addingTimeInterval(20)
            var rgb = [UInt8](repeating: 0, count: 4)
            while Date() < deadline {
                if counter.label == "\(number)", let image = app.screenshot().image.cgImage {
                    // Sample a patch above the center to avoid the loading badge.
                    let rect = CGRect(x: image.width / 2, y: image.height * 2 / 5, width: 4, height: 4)
                    if let patch = image.cropping(to: rect) {
                        rgb.withUnsafeMutableBytes { bytes in
                            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
                            context.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                        }
                        if rgb[channel] > 170 && rgb[(channel + 1) % 3] < 90 && rgb[(channel + 2) % 3] < 90 {
                            print("Verified rendered PDF page \(number), RGBA \(rgb)")
                            return
                        }
                    }
                }
                Thread.sleep(forTimeInterval: 0.3)
            }
            XCTFail("Expected \(number), observed \(counter.label), sample \(rgb). \(app.debugDescription.prefix(1800))")
        }
        func drag(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: x1, dy: y1))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: x2, dy: y2))
            from.press(forDuration: 0.1, thenDragTo: to)
        }
        check(1, channel: 0)
        drag(0.25, 0.45, 0.75, 0.45)
        check(2, channel: 1)
        drag(0.5, 0.57, 0.5, 0.25)
        check(3, channel: 2)
        drag(0.75, 0.45, 0.25, 0.45)
        check(2, channel: 1)
        app.buttons["reader.previous"].tap()
        check(1, channel: 0)
        app.buttons["reader.next"].tap()
        check(2, channel: 1)
    }
}
