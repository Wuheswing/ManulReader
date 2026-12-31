import Foundation
import Compression

// MARK: - Random Access Byte Source

protocol RandomAccessByteSource: Sendable {
    var totalLength: Int64 { get async throws }
    func readBytes(offset: Int64, length: Int) async throws -> Data
}

final class LocalFileByteSource: RandomAccessByteSource, @unchecked Sendable {
    let fileURL: URL
    private let cachedLength: Int64

    init(fileURL: URL) throws {
        self.fileURL = fileURL
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        self.cachedLength = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }

    var totalLength: Int64 {
        get async throws { cachedLength }
    }

    func readBytes(offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let safeOffset = max(0, offset)
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(safeOffset))
        return (try handle.read(upToCount: length)) ?? Data()
    }
}

/// HTTP Range random-access byte source backed by a dynamic endpoint resolver.
/// On HTTP 401/403/410 (e.g. expired Baidu Netdisk `dlink`), refreshes the endpoint once and retries.
actor HTTPRangeByteSource: RandomAccessByteSource {
    private let resolveEndpoint: @Sendable (Bool) async throws -> ResolvedRangeEndpoint
    private let client: RangeHTTPClient
    private var cachedLength: Int64?
    private var fallbackFile: Data?

    init(
        client: RangeHTTPClient = .shared,
        knownLength: Int64? = nil,
        resolveEndpoint: @escaping @Sendable (_ forceRefresh: Bool) async throws -> ResolvedRangeEndpoint
    ) {
        self.client = client
        self.cachedLength = knownLength
        self.resolveEndpoint = resolveEndpoint
    }

    var totalLength: Int64 {
        get async throws {
            if let cachedLength, cachedLength > 0 {
                return cachedLength
            }
            let endpoint = try await resolveEndpoint(false)
            do {
                let len = try await client.probeTotalLength(endpoint: endpoint)
                cachedLength = len
                return len
            } catch {
                let refreshed = try await resolveEndpoint(true)
                let len = try await client.probeTotalLength(endpoint: refreshed)
                cachedLength = len
                return len
            }
        }
    }

    func readBytes(offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        if let fallbackFile, offset >= 0, offset <= Int64(fallbackFile.count), length <= fallbackFile.count - Int(offset),
           let slice = fallbackFile.safeSlice(offset: Int(offset), length: length) { return slice }
        let endpoint = try await resolveEndpoint(false)
        let result: (bytes: Data, wholeFile: Data?)
        do {
            result = try await client.fetchRange(endpoint: endpoint, offset: offset, length: length)
        } catch let err as ProviderError {
            switch err {
            case .unauthorized, .httpError(410, _), .httpError(403, _):
                let refreshed = try await resolveEndpoint(true)
                result = try await client.fetchRange(endpoint: refreshed, offset: offset, length: length)
            default:
                throw err
            }
        }
        if let file = result.wholeFile { fallbackFile = file }
        return result.bytes
    }
}

// MARK: - Streaming ZIP32 / ZIP64 / CBZ / EPUB Archive

struct ZipEntry: Sendable, Identifiable {
    var id: String { "\(localHeaderOffset)::\(fileName)" }
    let fileName: String
    let compressionMethod: UInt16
    let compressedSize: Int64
    let uncompressedSize: Int64
    let localHeaderOffset: Int64
    let isUTF8: Bool
}

actor StreamingZipArchive {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let zip64LocatorSignature: UInt32 = 0x07064b50
    private static let zip64EOCDSignature: UInt32 = 0x06064b50
    private static let cdHeaderSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50
    private static let maxTailScanBytes: Int64 = 65_557 // 22-byte EOCD + 65,535-byte max comment

    private let source: RandomAccessByteSource
    private var fileSize: Int64 = 0
    private var cachedEntries: [ZipEntry]?

    init(source: RandomAccessByteSource) {
        self.source = source
    }

    /// Parses only the ZIP tail (EOCD / ZIP64 EOCD) and Central Directory.
    /// Zero full-file download even for 20+ GB archives on Baidu Netdisk or WebDAV.
    func imageEntries() async throws -> [ZipEntry] {
        if let cachedEntries {
            return cachedEntries
        }

        let total = try await source.totalLength
        guard total >= 22 else {
            throw ProviderError.unsupportedArchive("文件过小，不是有效的 ZIP / CBZ 归档")
        }
        self.fileSize = total

        let tailLen = Int(min(total, Self.maxTailScanBytes))
        let tailOffset = total - Int64(tailLen)
        let tail = try await source.readBytes(offset: tailOffset, length: tailLen)

        guard let eocdRelativeOffset = Self.findEOCDOffset(in: tail) else {
            throw ProviderError.unsupportedArchive("未找到 ZIP 目录索引 (EOCD)")
        }

        guard let cdSize32 = tail.readUInt32LE(at: eocdRelativeOffset + 12),
              let cdOffset32 = tail.readUInt32LE(at: eocdRelativeOffset + 16) else {
            throw ProviderError.parsingFailed("EOCD 字段不完整")
        }

        var cdSize = Int64(cdSize32)
        var cdOffset = Int64(cdOffset32)

        // Check for ZIP64 EOCD Locator immediately preceding EOCD (20 bytes)
        let locatorRelative = eocdRelativeOffset - 20
        var needZip64 = (cdSize32 == 0xFFFFFFFF || cdOffset32 == 0xFFFFFFFF)
        var zip64EOCDOffset: Int64?

        if locatorRelative >= 0,
           tail.readUInt32LE(at: locatorRelative) == Self.zip64LocatorSignature,
           let recordOffset = tail.readUInt64LE(at: locatorRelative + 8) {
            zip64EOCDOffset = Int64(bitPattern: recordOffset)
            needZip64 = true
        }

        if needZip64, let z64Offset = zip64EOCDOffset, z64Offset >= 0, z64Offset + 56 <= total {
            let z64Record = try await source.readBytes(offset: z64Offset, length: 56)
            if z64Record.readUInt32LE(at: 0) == Self.zip64EOCDSignature,
               let size64 = z64Record.readUInt64LE(at: 40),
               let offset64 = z64Record.readUInt64LE(at: 48) {
                cdSize = Int64(bitPattern: size64)
                cdOffset = Int64(bitPattern: offset64)
            }
        }

        guard cdOffset >= 0, cdSize > 0, cdOffset + cdSize <= total else {
            throw ProviderError.parsingFailed("ZIP Central Directory 偏移异常")
        }
        guard cdSize <= 64 * 1024 * 1024 else {
            throw ProviderError.unsupportedArchive("归档索引异常庞大（超过 64MB）")
        }

        let cdData = try await source.readBytes(offset: cdOffset, length: Int(cdSize))
        let entries = Self.parseCentralDirectory(cdData)
        guard !entries.isEmpty else {
            throw ProviderError.unsupportedArchive("归档内未发现可阅读的图片页面")
        }
        self.cachedEntries = entries
        return entries
    }

    /// Reads and decompresses a single page entry directly from its byte offset.
    func extractEntry(_ entry: ZipEntry) async throws -> Data {
        if fileSize == 0 {
            fileSize = try await source.totalLength
        }

        guard entry.compressionMethod == 0 || entry.compressionMethod == 8 else {
            throw ProviderError.unsupportedArchive("不支持的 ZIP 压缩算法 (\(entry.compressionMethod))")
        }

        // Single round-trip prefetch covers the local header + filename + typical extra field + compressed payload
        let maxPrefetchHeader: Int64 = 30 + 512
        let available = max(0, fileSize - entry.localHeaderOffset)
        let prefetchLength = Int(min(available, maxPrefetchHeader + entry.compressedSize))
        guard prefetchLength >= 30 else {
            throw ProviderError.parsingFailed("本地文件头超出文件边界")
        }

        let buffer = try await source.readBytes(offset: entry.localHeaderOffset, length: prefetchLength)
        guard buffer.readUInt32LE(at: 0) == Self.localHeaderSignature,
              let localNameLen = buffer.readUInt16LE(at: 26),
              let localExtraLen = buffer.readUInt16LE(at: 28) else {
            throw ProviderError.parsingFailed("无效的 ZIP 本地文件头")
        }

        let payloadStart = 30 + Int(localNameLen) + Int(localExtraLen)
        let payloadEnd = payloadStart + Int(entry.compressedSize)

        let compressedPayload: Data
        if payloadEnd <= buffer.count {
            compressedPayload = Data(buffer[buffer.startIndex + payloadStart ..< buffer.startIndex + payloadEnd])
        } else {
            // Rare case: extra field exceeded 512 bytes; issue exact follow-up read
            compressedPayload = try await source.readBytes(
                offset: entry.localHeaderOffset + Int64(payloadStart),
                length: Int(entry.compressedSize)
            )
        }

        if entry.compressionMethod == 0 {
            return compressedPayload
        }

        return try Self.inflateRawDeflate(
            compressedPayload,
            expectedSize: entry.uncompressedSize > 0 ? Int(min(entry.uncompressedSize, 80 * 1024 * 1024)) : 0
        )
    }

    // MARK: - Parsers

    private static func findEOCDOffset(in tail: Data) -> Int? {
        guard tail.count >= 22 else { return nil }
        var pos = tail.count - 22
        while pos >= 0 {
            if tail.readUInt32LE(at: pos) == eocdSignature {
                if let commentLen = tail.readUInt16LE(at: pos + 20),
                   pos + 22 + Int(commentLen) == tail.count {
                    return pos
                }
            }
            pos -= 1
        }
        // Fallback scan even if trailing bytes exist
        pos = tail.count - 22
        while pos >= 0 {
            if tail.readUInt32LE(at: pos) == eocdSignature {
                return pos
            }
            pos -= 1
        }
        return nil
    }

    private static func parseCentralDirectory(_ data: Data) -> [ZipEntry] {
        var entries: [ZipEntry] = []
        var cursor = 0

        while cursor + 46 <= data.count {
            guard data.readUInt32LE(at: cursor) == cdHeaderSignature else {
                break
            }
            guard let gpFlag = data.readUInt16LE(at: cursor + 8),
                  let method = data.readUInt16LE(at: cursor + 10),
                  let compSize32 = data.readUInt32LE(at: cursor + 20),
                  let uncompSize32 = data.readUInt32LE(at: cursor + 24),
                  let nameLen = data.readUInt16LE(at: cursor + 28),
                  let extraLen = data.readUInt16LE(at: cursor + 30),
                  let commentLen = data.readUInt16LE(at: cursor + 32),
                  let localOffset32 = data.readUInt32LE(at: cursor + 42) else {
                break
            }

            let nameStart = cursor + 46
            let extraStart = nameStart + Int(nameLen)
            let nextCursor = extraStart + Int(extraLen) + Int(commentLen)
            guard nextCursor <= data.count else { break }

            let isUTF8 = (gpFlag & (1 << 11)) != 0
            let nameBytes = data.safeSlice(offset: nameStart, length: Int(nameLen)) ?? Data()
            let fileName = String.decodeArchiveFileName(nameBytes, isUTF8FlagSet: isUTF8)

            var compSize = Int64(compSize32)
            var uncompSize = Int64(uncompSize32)
            var localOffset = Int64(localOffset32)

            if (compSize32 == 0xFFFFFFFF || uncompSize32 == 0xFFFFFFFF || localOffset32 == 0xFFFFFFFF),
               let extraData = data.safeSlice(offset: extraStart, length: Int(extraLen)) {
                Self.applyZip64ExtraField(
                    extraData,
                    needUncompressed: uncompSize32 == 0xFFFFFFFF,
                    needCompressed: compSize32 == 0xFFFFFFFF,
                    needOffset: localOffset32 == 0xFFFFFFFF,
                    uncompressedSize: &uncompSize,
                    compressedSize: &compSize,
                    localHeaderOffset: &localOffset
                )
            }

            if Self.isReadableImageEntry(fileName) && compSize > 0 {
                entries.append(ZipEntry(
                    fileName: fileName,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset,
                    isUTF8: isUTF8
                ))
            }

            cursor = nextCursor
        }

        return entries.sorted {
            $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
        }
    }

    private static func applyZip64ExtraField(
        _ extra: Data,
        needUncompressed: Bool,
        needCompressed: Bool,
        needOffset: Bool,
        uncompressedSize: inout Int64,
        compressedSize: inout Int64,
        localHeaderOffset: inout Int64
    ) {
        var pos = 0
        while pos + 4 <= extra.count {
            guard let headerID = extra.readUInt16LE(at: pos),
                  let dataSize = extra.readUInt16LE(at: pos + 2) else {
                break
            }
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + Int(dataSize)
            guard fieldEnd <= extra.count else { break }

            if headerID == 0x0001 {
                var p = fieldStart
                if needUncompressed, p + 8 <= fieldEnd, let val = extra.readUInt64LE(at: p) {
                    uncompressedSize = Int64(bitPattern: val)
                    p += 8
                }
                if needCompressed, p + 8 <= fieldEnd, let val = extra.readUInt64LE(at: p) {
                    compressedSize = Int64(bitPattern: val)
                    p += 8
                }
                if needOffset, p + 8 <= fieldEnd, let val = extra.readUInt64LE(at: p) {
                    localHeaderOffset = Int64(bitPattern: val)
                }
                return
            }
            pos = fieldEnd
        }
    }

    private static func isReadableImageEntry(_ fileName: String) -> Bool {
        if fileName.hasSuffix("/") || fileName.hasSuffix("\\") { return false }
        let normalized = fileName.replacingOccurrences(of: "\\", with: "/")
        if normalized.contains("__MACOSX/") { return false }
        let base = (normalized as NSString).lastPathComponent
        if base.isEmpty || base.hasPrefix("._") || base == ".DS_Store" { return false }
        let ext = (base as NSString).pathExtension.lowercased()
        return RemoteEntry.supportedImageExtensions.contains(ext)
    }

    // MARK: - Raw RFC 1951 DEFLATE (Apple Compression COMPRESSION_ZLIB)

    static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        // Fast path when exact uncompressed size is known
        if expectedSize > 0 && expectedSize <= 48 * 1024 * 1024 {
            var output = Data(count: expectedSize)
            let decodedCount = output.withUnsafeMutableBytes { dstRaw -> Int in
                guard let dstBase = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compressed.withUnsafeBytes { srcRaw -> Int in
                    guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase,
                        expectedSize,
                        srcBase,
                        compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedCount > 0 {
                if decodedCount == expectedSize {
                    return output
                }
                return output.prefix(decodedCount)
            }
        }

        // Streaming fallback handles bit-3 data-descriptor entries where uncompressedSize == 0
        return try inflateStreaming(compressed)
    }

    private static func inflateStreaming(_ compressed: Data) throws -> Data {
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }

        var stream = compression_stream(
            dst_ptr: dummy,
            dst_size: 0,
            src_ptr: dummy,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw ProviderError.decompressionFailed("初始化 DEFLATE 解压器失败")
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuffer.deallocate() }

        var result = Data()
        try compressed.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = srcBase
            stream.src_size = compressed.count

            let maxOutputBytes = 64 * 1024 * 1024
            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = chunkSize

                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    result.append(dstBuffer, count: produced)
                    if result.count > maxOutputBytes {
                        throw ProviderError.decompressionFailed("单页图片解压体积超过 64MB 安全上限")
                    }
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return
                default:
                    throw ProviderError.decompressionFailed("DEFLATE 数据流损坏或已截断")
                }
            }
        }
        return result
    }
}
