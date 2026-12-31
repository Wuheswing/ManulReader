import Foundation
import CoreGraphics

/// Core Graphics pulls arbitrary bytes synchronously. Keep all PDF work on a
/// dedicated serial queue, never on the main actor or the Swift executor.
final class StreamingPDF: @unchecked Sendable {
    private let queue = DispatchQueue(label: "manul.pdf", qos: .userInitiated)
    private let input: PDFInput
    private var document: CGPDFDocument?

    init(source: RandomAccessByteSource, length: Int64) {
        input = PDFInput(source: source, length: length)
    }

    private func perform<T>(_ work: @escaping (CGPDFDocument) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    input.failure = nil
                    let pdf = try open()
                    let value = try work(pdf)
                    if let error = input.failure { throw error }
                    continuation.resume(returning: value)
                } catch {
                    // A failed range may leave incomplete PDF objects in CG's cache.
                    document = nil
                    continuation.resume(throwing: input.failure ?? error)
                }
            }
        }
    }

    private func open() throws -> CGPDFDocument {
        if let document { return document }
        guard input.length > 0 else { throw ProviderError.parsingFailed("PDF 文件为空") }
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, offset, count in
                guard let info else { return 0 }
                let input = Unmanaged<PDFInput>.fromOpaque(info).takeUnretainedValue()
                return input.read(buffer, offset: offset, count: count)
            },
            releaseInfo: { info in
                if let info { Unmanaged<PDFInput>.fromOpaque(info).release() }
            }
        )
        let retained = Unmanaged.passRetained(input)
        guard let provider = CGDataProvider(directInfo: retained.toOpaque(), size: input.length, callbacks: &callbacks) else {
            retained.release()
            throw ProviderError.parsingFailed("无法创建 PDF 数据源")
        }
        guard let pdf = CGPDFDocument(provider) else {
            throw ProviderError.parsingFailed("无法解析 PDF，请检查文件和网盘授权")
        }
        guard pdf.isUnlocked else { throw ProviderError.parsingFailed("PDF 需要密码，请先解锁") }
        document = pdf
        return pdf
    }

    func pageCount() async throws -> Int {
        try await perform { $0.numberOfPages }
    }

    func render(_ index: Int) async throws -> CGImage {
        try await perform { pdf in
            guard index >= 0, index < pdf.numberOfPages, let page = pdf.page(at: index + 1) else {
                throw ProviderError.parsingFailed("无法读取 PDF 第 \(index + 1) 页")
            }
            let box = page.getBoxRect(.cropBox)
            let rotated = page.rotationAngle % 180 != 0
            let w = rotated ? box.height : box.width
            let h = rotated ? box.width : box.height
            guard w.isFinite, h.isFinite, w > 0, h > 0 else {
                throw ProviderError.parsingFailed("PDF 页面尺寸异常")
            }
            let longest = max(w, h)
            let width = max(1, Int((w / longest * 2200).rounded()))
            let height = max(1, Int((h / longest * 2200).rounded()))
            guard let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw ProviderError.parsingFailed("PDF 渲染内存不足")
            }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            cg.setFillColor(gray: 1, alpha: 1)
            cg.fill(rect)
            cg.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            cg.drawPDFPage(page)
            guard let image = cg.makeImage() else { throw ProviderError.parsingFailed("PDF 渲染失败") }
            return image
        }
    }
}

final class PDFInput {
    let source: RandomAccessByteSource
    let length: Int64
    var failure: Error?
    private let blockSize: Int64 = 512 * 1024
    private let blocks = NSCache<NSNumber, NSData>()
    private let lock = NSLock()

    init(source: RandomAccessByteSource, length: Int64) {
        self.source = source
        self.length = length
        blocks.countLimit = 32
    }

    func read(_ buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil, offset >= 0, offset < length, count > 0 else { return 0 }
        let requested = min(count, Int(length - offset))
        var copied = 0
        do {
            while copied < requested {
                let position = offset + Int64(copied)
                let start = position - position % blockSize
                let key = NSNumber(value: start)
                let data: NSData
                if let cached = blocks.object(forKey: key) {
                    data = cached
                } else {
                    let size = Int(min(blockSize, length - start))
                    let bytes = try PDFRead().fetch(source, offset: start, size: size)
                    guard bytes.count == size else { throw ProviderError.parsingFailed("PDF 分片不完整") }
                    data = bytes as NSData
                    blocks.setObject(data, forKey: key)
                }
                let skip = Int(position - start)
                let n = min(requested - copied, data.length - skip)
                buffer.advanced(by: copied).copyMemory(from: data.bytes.advanced(by: skip), byteCount: n)
                copied += n
            }
            return copied
        } catch {
            failure = error
            return 0
        }
    }
}

/// Single writer publishes the result before signalling the synchronous callback.
private final class PDFRead: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var result: Result<Data, Error>?

    func fetch(_ source: RandomAccessByteSource, offset: Int64, size: Int) throws -> Data {
        let task = Task.detached(priority: .userInitiated) { [self] in
            defer { ready.signal() }
            do { self.result = .success(try await source.readBytes(offset: offset, length: size)) }
            catch { self.result = .failure(error) }
        }
        guard ready.wait(timeout: .now() + 90) == .success, let result = self.result else {
            task.cancel()
            throw URLError(.timedOut)
        }
        return try result.get()
    }
}
