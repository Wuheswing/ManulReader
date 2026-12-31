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
            writer.setFillColor(gray: gray, alpha: 1)
            writer.fill(box)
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
            let bytes = image.dataProvider!.data!
            let ptr = CFDataGetBytePtr(bytes)!
            let offset = image.bytesPerRow * 100 + 400
            let rgba = (0..<4).map { ptr[offset + $0] }
            let corner = (0..<4).map { ptr[$0] }
            let sample = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                   bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            sample.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            let tone = sample.data!.load(fromByteOffset: 36, as: UInt8.self)
            print("Page \(index): w=\(image.width) h=\(image.height) bpp=\(image.bitsPerPixel) bpr=\(image.bytesPerRow) alpha=\(image.alphaInfo.rawValue) cs=\(String(describing: image.colorSpace?.name)) corner=\(corner) p100=\(rgba) gray8x8=\(tone)")
            if index == 0 ? tone >= 10 : tone <= 245 {
                let raw = output as Data
                let directDoc = CGPDFDocument(CGDataProvider(data: output)!)!
                let directPage = directDoc.page(at: index + 1)!
                let dRect = CGRect(x: 0, y: 0, width: 200, height: 300)
                let dCG = CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                dCG.setFillColor(gray: 1, alpha: 1)
                dCG.fill(dRect)
                dCG.drawPDFPage(directPage)
                let dPtr = dCG.data!.assumingMemoryBound(to: UInt8.self)
                let dRGBA = (0..<4).map { dPtr[dCG.bytesPerRow * 100 + 400 + $0] }
                let dRectGray = CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8,
                                          bytesPerRow: 200, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)!
                dRectGray.setFillColor(gray: 1, alpha: 1)
                dRectGray.fill(dRect)
                dRectGray.drawPDFPage(directPage)
                let dG = dRectGray.data!.load(fromByteOffset: 200 * 100 + 100, as: UInt8.self)
                print("Direct page \(index): crop=\(directPage.getBoxRect(.cropBox)) media=\(directPage.getBoxRect(.mediaBox)) rot=\(directPage.rotationAngle) dRGBA=\(dRGBA) dGray=\(dG) pdfLen=\(raw.count)")
                let ascii = String(decoding: raw, as: UTF8.self)
                print("PDF content (first 1200):\n\(ascii.prefix(1200))")
            }
            precondition(index == 0 ? tone < 10 : tone > 245, "Page \(index) tone \(tone)")
        }
        let reads = await file.reads
        precondition(reads == 1)
        print("PDF open, retry, random page rendering and block reuse passed")
    }
}
