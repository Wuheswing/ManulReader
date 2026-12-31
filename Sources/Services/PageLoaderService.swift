import Foundation
import UIKit

/// Unified two-tier LRU page cache (memory `NSCache` + disk cache in `Caches/ManulPageCache`).
final class PageMemoryCache: @unchecked Sendable {
    static let shared = PageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.totalCostLimit = 180 * 1024 * 1024 // ~180 MB RAM budget
        cache.countLimit = 48
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

/// Active reading session for a single `MangaChapter`.
/// Streams pages lazily over HTTP Range (Baidu Netdisk / WebDAV / OPDS) for CBZ/ZIP/EPUB/Image Folders,
/// with automatic progressive disk-buffer fallback for RAR/CBR/PDF and non-Range servers.
actor ChapterPageSession {
    let chapter: MangaChapter
    private let source: MangaSource?

    private var remotePDF: StreamingPDF?
    private var zipArchive: StreamingZipArchive?
    private var zipEntries: [ZipEntry] = []
    private var rarEntryNames: [String] = []
    private var resolvedImageRefs: [RemoteImageRef] = []
    private var localImageURLs: [URL] = []
    private var resolvedLocalURL: URL?
    private var securityLease: SecurityScopedLease?
    private var totalPagesCached = 0
    private var isInitialized = false

    private var baiduClient: BaiduNetdiskClient?
    private var webdavClient: WebDAVClient?
    private var opdsClient: OPDSClient?

    init(chapter: MangaChapter, source: MangaSource?) {
        self.chapter = chapter
        self.source = source
    }

    func prepare(onStatus: (@Sendable (String) async -> Void)? = nil) async throws -> Int {
        if isInitialized {
            return totalPagesCached
        }

        // Check offline cached folder first
        if chapter.isDownloadedOffline,
           let offlineDir = offlineChapterDirectory(for: chapter.id),
           FileManager.default.fileExists(atPath: offlineDir.path) {
            let imgs = LocalArchiveService.listImageURLs(in: offlineDir)
            if !imgs.isEmpty {
                localImageURLs = imgs
                totalPagesCached = imgs.count
                isInitialized = true
                return totalPagesCached
            }
        }

        // Demo books or local relative path
        if chapter.format == .demo || (chapter.sourceType == .local && chapter.localRelativePath != nil) {
            let localURL = resolveLocalURL()
            guard let localURL else {
                throw ProviderError.fileNotFound("本地漫画文件已移动或丢失")
            }
            resolvedLocalURL = localURL
            try await prepareLocal(url: localURL)
            isInitialized = true
            return totalPagesCached
        }

        if chapter.sourceType == .local {
            guard let localURL = resolveLocalURL() else {
                throw ProviderError.fileNotFound("未能访问所选本地文件，请重新导入")
            }
            resolvedLocalURL = localURL
            securityLease = SecurityScopedLease(url: localURL)
            try await prepareLocal(url: localURL)
            isInitialized = true
            return totalPagesCached
        }

        // Remote source streaming
        guard let source else {
            throw ProviderError.fileNotFound("未找到对应的网盘或服务器配置")
        }

        switch chapter.sourceType {
        case .baiduNetdisk:
            let client = BaiduNetdiskClient(source: source)
            self.baiduClient = client
            if chapter.format == .imageFolder {
                await onStatus?("正在加载百度网盘图集列表...")
                if chapter.imageRefs.isEmpty {
                    let entries = try await client.listDirectory(at: chapter.remotePath)
                    let imgs = entries.filter { $0.isImageFile }
                    resolvedImageRefs = imgs.map {
                        RemoteImageRef(name: $0.name, path: $0.path, size: $0.size, fsId: $0.fsId, downloadURL: $0.downloadURL)
                    }
                } else {
                    resolvedImageRefs = chapter.imageRefs
                }
                guard !resolvedImageRefs.isEmpty else {
                    throw ProviderError.fileNotFound("该图集目录中未找到图片文件")
                }
                let ids = resolvedImageRefs.compactMap(\.fsId)
                Task { await client.prefetchDlinks(fsIds: ids) }
                totalPagesCached = resolvedImageRefs.count
            } else {
                try await prepareRemoteArchive(
                    rangeByteSource: {
                        client.makeRangeByteSource(
                            fsId: self.chapter.remoteFsId,
                            path: self.chapter.remotePath,
                            knownSize: self.chapter.fileSize
                        )
                    },
                    resolveEndpoint: { forceRefresh in
                        try await client.resolveStreamEndpoint(
                            fsId: self.chapter.remoteFsId,
                            path: self.chapter.remotePath,
                            knownSize: self.chapter.fileSize > 0 ? self.chapter.fileSize : nil,
                            forceRefresh: forceRefresh
                        )
                    },
                    onStatus: onStatus
                )
            }

        case .webdav:
            let pwd = KeychainHelper.password(for: source.id)
            let client = WebDAVClient(source: source, password: pwd)
            self.webdavClient = client
            if chapter.format == .imageFolder {
                await onStatus?("正在加载 WebDAV 图集列表...")
                if chapter.imageRefs.isEmpty {
                    let entries = try await client.listDirectory(at: chapter.remotePath)
                    let imgs = entries.filter { $0.isImageFile }
                    resolvedImageRefs = imgs.map {
                        RemoteImageRef(name: $0.name, path: $0.path, size: $0.size, fsId: $0.fsId, downloadURL: $0.downloadURL)
                    }
                } else {
                    resolvedImageRefs = chapter.imageRefs
                }
                guard !resolvedImageRefs.isEmpty else {
                    throw ProviderError.fileNotFound("该 WebDAV 目录中未找到图片文件")
                }
                totalPagesCached = resolvedImageRefs.count
            } else {
                let webdavByteSource = try client.makeRangeByteSource(path: chapter.remotePath, knownSize: chapter.fileSize)
                let fileURL = try client.buildURL(for: client.normalizePath(chapter.remotePath), isDirectory: false)
                let cred: HTTPAuthCredential? = (source.username.isEmpty && pwd.isEmpty)
                    ? nil
                    : HTTPAuthCredential(username: source.username, password: pwd)
                var headers: [String: String] = ["User-Agent": "ManulReader-iOS/1.0"]
                if let cred, let data = "\(cred.username):\(cred.password)".data(using: .utf8) {
                    headers["Authorization"] = "Basic \(data.base64EncodedString())"
                }
                let capturedHeaders = headers
                let knownLen: Int64? = chapter.fileSize > 0 ? chapter.fileSize : nil

                try await prepareRemoteArchive(
                    rangeByteSource: { webdavByteSource },
                    resolveEndpoint: { _ in
                        ResolvedRangeEndpoint(url: fileURL, headers: capturedHeaders, knownTotalLength: knownLen, credential: cred)
                    },
                    onStatus: onStatus
                )
            }

        case .opds:
            let pwd = KeychainHelper.password(for: source.id)
            let client = OPDSClient(source: source, password: pwd)
            self.opdsClient = client
            guard let dl = chapter.remoteDownloadURL ?? (chapter.remotePath.hasPrefix("http") ? chapter.remotePath : nil),
                  let dlURL = URL(string: dl) else {
                throw ProviderError.invalidURL("OPDS 条目缺少直链")
            }
            let opdsByteSource = try client.makeRangeByteSource(downloadURLString: dl, knownSize: chapter.fileSize)
            let cred = client.credential
            let knownLen: Int64? = chapter.fileSize > 0 ? chapter.fileSize : nil

            try await prepareRemoteArchive(
                rangeByteSource: { opdsByteSource },
                resolveEndpoint: { _ in
                    ResolvedRangeEndpoint(url: dlURL, headers: ["User-Agent": "ManulReader-iOS/1.0"], knownTotalLength: knownLen, credential: cred)
                },
                onStatus: onStatus
            )

        case .local:
            break
        }

        isInitialized = true
        return totalPagesCached
    }

    private func prepareRemoteArchive(
        rangeByteSource: () -> HTTPRangeByteSource,
        resolveEndpoint: @escaping @Sendable (Bool) async throws -> ResolvedRangeEndpoint,
        onStatus: (@Sendable (String) async -> Void)?
    ) async throws {
        // Reuse already-buffered local archive cache immediately
        let cachedURL = streamCachedArchiveURL()
        if FileManager.default.fileExists(atPath: cachedURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: cachedURL.path),
           ((attrs[.size] as? NSNumber)?.int64Value ?? 0) > 128 {
            await onStatus?("已命中本地流式归档缓存，正在打开...")
            do {
                try await prepareLocal(url: cachedURL)
                resolvedLocalURL = cachedURL
                return
            } catch {
                // An interrupted or invalid cache must not permanently break Retry.
                try? FileManager.default.removeItem(at: cachedURL)
            }
        }

        // PDF and ZIP containers require different random access parsers.
        if chapter.format == .pdf {
            await onStatus?("正在分段读取 PDF…")
            do {
                let source = rangeByteSource()
                let length = try await source.totalLength
                let pdf = StreamingPDF(source: source, length: length)
                let count = try await pdf.pageCount()
                guard count > 0 else { throw ProviderError.parsingFailed("PDF 没有可读页面") }
                remotePDF = pdf
                totalPagesCached = count
                return
            } catch ProviderError.rangeNotSupported(_) {
                await onStatus?("网盘不支持分段读取，正在缓存完整 PDF…")
            }
        } else if chapter.format.supportsRemoteRangeStreaming {
            await onStatus?("正在通过 HTTP Range 免解压读取目录索引...")
            do {
                let archive = StreamingZipArchive(source: rangeByteSource())
                let entries = try await archive.imageEntries()
                self.zipArchive = archive
                self.zipEntries = entries
                self.totalPagesCached = entries.count
                return
            } catch {
                // Fall back gracefully to disk-buffered download if Range is blocked or archive tail is unusual
                await onStatus?("Range 免解压受阻（\(error.localizedDescription)），正在切换流式缓存加载...")
            }
        }

        // Progressive disk-buffered path for RAR / CBR / PDF and non-Range ZIP fallbacks
        let localArchive = try await streamDownloadRemoteArchiveToCache(
            destinationURL: cachedURL,
            resolveEndpoint: resolveEndpoint,
            onStatus: onStatus
        )
        resolvedLocalURL = localArchive
        try await prepareLocal(url: localArchive)
    }

    private func streamDownloadRemoteArchiveToCache(
        destinationURL: URL,
        resolveEndpoint: @escaping @Sendable (Bool) async throws -> ResolvedRangeEndpoint,
        onStatus: (@Sendable (String) async -> Void)?
    ) async throws -> URL {
        let formatLabel = chapter.format.label
        await onStatus?("正在流式缓存 \(formatLabel) 归档以解析页面...")

        let endpoint = try await resolveEndpoint(false)
        do {
            try await RangeHTTPClient.shared.downloadToFile(endpoint: endpoint, destinationURL: destinationURL) { done, total in
                let doneMB = String(format: "%.1f", Double(done) / 1_048_576.0)
                if total > 0 {
                    let pct = min(100, Int((Double(done) / Double(total)) * 100.0))
                    let totalMB = String(format: "%.1f", Double(total) / 1_048_576.0)
                    await onStatus?("正在流式缓冲 \(formatLabel) 章节 \(pct)% (\(doneMB) MB / \(totalMB) MB)...")
                } else {
                    await onStatus?("正在流式缓冲 \(formatLabel) 章节（已下载 \(doneMB) MB）...")
                }
            }
        } catch let err as ProviderError {
            switch err {
            case .unauthorized, .httpError(410, _), .httpError(403, _):
                let refreshed = try await resolveEndpoint(true)
                try await RangeHTTPClient.shared.downloadToFile(endpoint: refreshed, destinationURL: destinationURL) { done, total in
                    let doneMB = String(format: "%.1f", Double(done) / 1_048_576.0)
                    if total > 0 {
                        let pct = min(100, Int((Double(done) / Double(total)) * 100.0))
                        let totalMB = String(format: "%.1f", Double(total) / 1_048_576.0)
                        await onStatus?("正在流式缓冲 \(formatLabel) 章节 \(pct)% (\(doneMB) MB / \(totalMB) MB)...")
                    } else {
                        await onStatus?("正在流式缓冲 \(formatLabel) 章节（已下载 \(doneMB) MB）...")
                    }
                }
            default:
                throw err
            }
        }
        return destinationURL
    }

    func pageCount() -> Int {
        totalPagesCached
    }

    func loadPage(at index: Int) async throws -> UIImage {
        if !isInitialized {
            _ = try await prepare()
        }
        guard index >= 0 && index < totalPagesCached else {
            throw ProviderError.fileNotFound("页码越界：\(index)")
        }

        let cacheKey = "\(chapter.id.uuidString)_p\(index)"
        if let mem = PageMemoryCache.shared.image(forKey: cacheKey) {
            return mem
        }

        // Check disk cache for remote chapters
        let diskFile = diskCacheURL(forKey: cacheKey)
        if chapter.sourceType != .local && chapter.format != .demo,
           let cachedData = try? Data(contentsOf: diskFile),
           let diskImg = LocalArchiveService.decodeNormalizedImage(from: cachedData) {
            PageMemoryCache.shared.insert(diskImg, forKey: cacheKey)
            return diskImg
        }

        let image: UIImage
        var rawBytesToCache: Data?

        if !localImageURLs.isEmpty {
            let data = try Data(contentsOf: localImageURLs[index])
            guard let img = LocalArchiveService.decodeNormalizedImage(from: data) else {
                throw ProviderError.parsingFailed("无法解码图片：\(localImageURLs[index].lastPathComponent)")
            }
            image = img
        } else if let remotePDF {
            image = UIImage(cgImage: try await remotePDF.render(index))
        } else if chapter.format == .pdf, let url = resolvedLocalURL {
            guard let img = LocalArchiveService.renderPDFPage(at: url, index: index)?.normalizedUpImage() else {
                throw ProviderError.parsingFailed("PDF 第 \(index + 1) 页渲染失败")
            }
            image = img
        } else if (chapter.format == .cbr || chapter.format == .rar), let url = resolvedLocalURL {
            let name = rarEntryNames[index]
            let data = try LocalArchiveService.extractRARImage(at: url, entryName: name)
            guard let img = LocalArchiveService.decodeNormalizedImage(from: data) else {
                throw ProviderError.parsingFailed("RAR 页面解码失败：\(name)")
            }
            image = img
        } else if let zipArchive, index < zipEntries.count {
            let data = try await zipArchive.extractEntry(zipEntries[index])
            guard let img = LocalArchiveService.decodeNormalizedImage(from: data) else {
                throw ProviderError.parsingFailed("压缩包页面解码失败：\(zipEntries[index].fileName)")
            }
            rawBytesToCache = data
            image = img
        } else if chapter.format == .imageFolder && index < resolvedImageRefs.count {
            let ref = resolvedImageRefs[index]
            let data: Data
            if let baiduClient {
                data = try await baiduClient.fetchImageBytes(fsId: ref.fsId, path: ref.path, size: ref.size)
            } else if let webdavClient {
                data = try await webdavClient.fetchImageBytes(path: ref.path)
            } else {
                throw ProviderError.fileNotFound("未配置图集读取通道")
            }
            guard let img = LocalArchiveService.decodeNormalizedImage(from: data) else {
                throw ProviderError.parsingFailed("网络图片解码失败：\(ref.name)")
            }
            rawBytesToCache = data
            image = img
        } else {
            throw ProviderError.fileNotFound("无法定位第 \(index + 1) 页数据")
        }

        PageMemoryCache.shared.insert(image, forKey: cacheKey)
        if let rawBytesToCache {
            try? rawBytesToCache.write(to: diskFile, options: .atomic)
        }
        return image
    }

    func prefetch(around currentIndex: Int, ahead: Int) {
        guard currentIndex >= 0, currentIndex < totalPagesCached - 1, ahead > 0 else { return }
        let count = min(totalPagesCached - currentIndex - 1, min(ahead, chapter.format == .pdf ? 1 : 8))
        for idx in (currentIndex + 1)..<(currentIndex + 1 + count) {
            let key = "\(chapter.id.uuidString)_p\(idx)"
            if PageMemoryCache.shared.image(forKey: key) != nil { continue }
            Task {
                _ = try? await self.loadPage(at: idx)
            }
        }
    }

    /// Downloads all pages of the current chapter to local persistent storage for offline reading.
    func downloadAllPagesOffline(onProgress: @Sendable (Int, Int) async -> Void) async throws -> URL {
        let total = try await prepare()
        guard let targetDir = offlineChapterDirectory(for: chapter.id) else {
            throw ProviderError.parsingFailed("无法创建离线缓存目录")
        }
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        for idx in 0..<total {
            try Task.checkCancellation()
            let fileURL = targetDir.appendingPathComponent(String(format: "%04d.jpg", idx + 1))
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                let img = try await loadPage(at: idx)
                guard let data = img.jpegData(compressionQuality: 0.90) else {
                    throw ProviderError.parsingFailed("无法编码离线页面")
                }
                try data.write(to: fileURL, options: .atomic)
            }
            await onProgress(idx + 1, total)
        }
        return targetDir
    }

    // MARK: - Helpers

    private func prepareLocal(url: URL) async throws {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        guard exists else {
            throw ProviderError.fileNotFound("文件不存在：\(url.lastPathComponent)")
        }

        if isDir.boolValue || chapter.format == .imageFolder || chapter.format == .demo {
            let imgs = LocalArchiveService.listImageURLs(in: url)
            guard !imgs.isEmpty else {
                throw ProviderError.unsupportedArchive("目录内未发现图片文件")
            }
            self.localImageURLs = imgs
            self.totalPagesCached = imgs.count
            return
        }

        switch chapter.format {
        case .cbz, .zip, .epub:
            let byteSource = try LocalFileByteSource(fileURL: url)
            let archive = StreamingZipArchive(source: byteSource)
            let entries = try await archive.imageEntries()
            self.zipArchive = archive
            self.zipEntries = entries
            self.totalPagesCached = entries.count
        case .pdf:
            let count = LocalArchiveService.pdfPageCount(at: url)
            guard count > 0 else {
                throw ProviderError.unsupportedArchive("无法打开 PDF 或页数为 0")
            }
            self.totalPagesCached = count
        case .cbr, .rar:
            let names = try LocalArchiveService.rarImageEntryNames(at: url)
            guard !names.isEmpty else {
                throw ProviderError.unsupportedArchive("RAR 归档内未找到图片页面")
            }
            self.rarEntryNames = names
            self.totalPagesCached = names.count
        default:
            throw ProviderError.unsupportedArchive("暂不支持此格式：\(chapter.format.label)")
        }
    }

    private func resolveLocalURL() -> URL? {
        if let rel = chapter.localRelativePath {
            let full = LocalArchiveService.appSupportRoot.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: full.path) {
                return full
            }
        }
        if let bookmark = chapter.localBookmarkData,
           let url = LocalArchiveService.resolveBookmark(bookmark) {
            return url
        }
        let pathURL = URL(fileURLWithPath: chapter.remotePath)
        if FileManager.default.fileExists(atPath: pathURL.path) {
            return pathURL
        }
        return nil
    }

    private func offlineChapterDirectory(for id: UUID) -> URL? {
        LocalArchiveService.localBooksDirectory.appendingPathComponent("offline_\(id.uuidString)", isDirectory: true)
    }

    private func streamCachedArchiveURL() -> URL {
        let ext = chapter.format.rawValue
        return LocalArchiveService.archiveStreamCacheDirectory.appendingPathComponent("arc_\(chapter.id.uuidString).\(ext)")
    }

    private func diskCacheURL(forKey key: String) -> URL {
        let safe = key.replacingOccurrences(of: "/", with: "_")
        return LocalArchiveService.pageCacheDirectory.appendingPathComponent("\(safe).img")
    }
}

private final class SecurityScopedLease: @unchecked Sendable {
    private let url: URL
    private let acquired: Bool

    init(url: URL) {
        self.url = url
        self.acquired = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if acquired {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

// MARK: - Orientation Normalization Helper

extension UIImage {
    /// Ensures pixel buffer matches visual `.up` orientation before Vision OCR, Contour, or CoreImage processing.
    func normalizedUpImage() -> UIImage {
        if imageOrientation == .up {
            return self
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
