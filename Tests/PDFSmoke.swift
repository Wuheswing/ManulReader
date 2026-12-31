import Foundation
import CoreGraphics

private actor MockFile: RandomAccessByteSource {
    let data: Data
    var totalLength: Int64 { Int64(data.count) }
    private(set) var reads = 0
    private var failOnce: Bool

    init(_ data: Data, failOnce: Bool = false) {
        self.data = data
        self.failOnce = failOnce
    }

    func readBytes(offset: Int64, length: Int) async throws -> Data {
        precondition(offset >= 0 && length > 0 && length <= 512 * 1024)
        if failOnce {
            failOnce = false
            throw URLError(.timedOut)
        }
        reads += 1
        return data.subdata(in: Int(offset)..<(Int(offset) + length))
    }
}

@main
struct PDFSmoke {
    static func main() async throws {
        let right = CGPoint(x: 90, y: 3)
        let left = CGPoint(x: -90, y: 3)
        for direction in [ReadingDirection.leftToRight, .rightToLeft] {
            let rtl = direction == .rightToLeft
            precondition(direction.pageTurn(translation: right, velocity: .zero) == rtl)
            precondition(direction.pageTurn(translation: left, velocity: .zero) == !rtl)
            precondition(direction.pageTurn(translation: CGPoint(x: 2, y: -90), velocity: .zero) == true)
            precondition(direction.pageTurn(translation: CGPoint(x: 2, y: 90), velocity: .zero) == false)
            precondition(direction.pageTurn(translation: CGPoint(x: 6, y: 1), velocity: .zero) == nil)
            precondition(direction.pageTurn(translation: CGPoint(x: 60, y: 60), velocity: .zero) == nil)
        }
        precondition(ReadingDirection.verticalWebtoon.pageTurn(translation: left, velocity: .zero) == nil)
        // Exercise a cross-block read and a short final block without a network.
        let block = 512 * 1024
        var sample = Data(repeating: 17, count: block)
        sample.append(Data(repeating: 42, count: 5))
        let input = PDFInput(source: MockFile(sample), length: Int64(sample.count))
        var buffer = [UInt8](repeating: 0, count: 12)
        let copied = buffer.withUnsafeMutableBytes {
            input.read($0.baseAddress!, offset: Int64(block - 2), count: $0.count)
        }
        precondition(copied == 7 && buffer == [17, 17, 42, 42, 42, 42, 42, 0, 0, 0, 0, 0])
        let output = NSMutableData()
        let consumer = CGDataConsumer(data: output)!
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let writer = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for gray in [CGFloat(0), CGFloat(1)] {
            writer.beginPDFPage(nil)
            writer.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            writer.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
            writer.endPDFPage()
        }
        writer.closePDF()
        let file = MockFile(output as Data, failOnce: true)
        let reader = StreamingPDF(source: file, length: Int64(output.length))
        do {
            _ = try await reader.pageCount()
            fatalError("Expected a network error")
        } catch let error as URLError {
            precondition(error.code == .timedOut)
        }
        let count = try await reader.pageCount()
        precondition(count == 2)
        for index in [1, 0, 1] {
            let image = try await reader.render(index)
            precondition(image.width == 1467 && image.height == 2200)
            // Sample via an explicit grayscale context, independent of native pixel packing.
            let sample = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                   bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            sample.draw(image, in: CGRect(x: -700, y: -1100, width: image.width, height: image.height))
            let tone = sample.data!.load(fromByteOffset: 36, as: UInt8.self)
            precondition(index == 0 ? tone < 10 : tone > 245, "Page \(index) tone \(tone)")
        }
        let reads = await file.reads
        precondition(reads == 1)
        print("PDF open, retry, random page rendering and block reuse passed")
    }
}
