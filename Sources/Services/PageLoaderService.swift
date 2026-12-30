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
/// Streams pages lazily over HTTP Range (Baidu Netdisk / WebDAV / OPDS) or from local files/PDF/RAR.
actor ChapterPageSession {
    let chapter: MangaChapter
    private let source: MangaSource?

    private var zipArchive: StreamingZipArchive?
    private var zipEntries: [ZipEntry] = []
    private var rarEntryNames: [String] = []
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

    func prepare() async throws -> Int {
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
                let refs = chapter.imageRefs
                let ids = refs.compactMap(\.fsId)
                Task { await client.prefetchDlinks(fsIds: ids) }
                totalPagesCached = refs.count
            } else if chapter.format.supportsRemoteRangeStreaming {
                let byteSource = client.makeRangeByteSource(
                    fsId: chapter.remoteFsId,
                    path: chapter.remotePath,
                    knownSize: chapter.fileSize
                )
                let archive = StreamingZipArchive(source: byteSource)
                let entries = try await archive.imageEntries()
                self.zipArchive = archive
                self.zipEntries = entries
                totalPagesCached = entries.count
            } else {
                throw ProviderError.unsupportedArchive(
                    "网盘内的 \(chapter.format.label) 文件受格式限制暂不支持免解压随机跳页，请先点击「离线缓存整话」后再阅读。"
                )
            }

        case .webdav:
            let pwd = KeychainHelper.password(for: source.id)
            let client = WebDAVClient(source: source, password: pwd)
            self.webdavClient = client
            if chapter.format == .imageFolder {
                totalPagesCached = chapter.imageRefs.count
            } else if chapter.format.supportsRemoteRangeStreaming {
                let byteSource = try client.makeRangeByteSource(path: chapter.remotePath, knownSize: chapter.fileSize)
                let archive = StreamingZipArchive(source: byteSource)
                let entries = try await archive.imageEntries()
                self.zipArchive = archive
                self.zipEntries = entries
                totalPagesCached = entries.count
            } else {
                throw ProviderError.unsupportedArchive(
                    "WebDAV 内的 \(chapter.format.label) 需先离线下载到本地后再解析。"
                )
            }

        case .opds:
            let pwd = KeychainHelper.password(for: source.id)
            let client = OPDSClient(source: source, password: pwd)
            self.opdsClient = client
            guard let dl = chapter.remoteDownloadURL ?? (chapter.remotePath.hasPrefix("http") ? chapter.remotePath : nil) else {
                throw ProviderError.invalidURL("OPDS 条目缺少直链")
            }
            if chapter.format.supportsRemoteRangeStreaming {
                let byteSource = try client.makeRangeByteSource(downloadURLString: dl, knownSize: chapter.fileSize)
                let archive = StreamingZipArchive(source: byteSource)
                let entries = try await archive.imageEntries()
                self.zipArchive = archive
                self.zipEntries = entries
                totalPagesCached = entries.count
            } else {
                throw ProviderError.unsupportedArchive("OPDS 内的 \(chapter.format.label) 请先离线缓存后阅读。")
            }

        case .local:
            break
        }

        isInitialized = true
        return totalPagesCached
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
           let diskImg = UIImage(data: cachedData)?.normalizedUpImage() {
            PageMemoryCache.shared.insert(diskImg, forKey: cacheKey)
            return diskImg
        }

        let image: UIImage
        var rawBytesToCache: Data?

        if !localImageURLs.isEmpty {
            let data = try Data(contentsOf: localImageURLs[index])
            guard let img = UIImage(data: data)?.normalizedUpImage() else {
                throw ProviderError.parsingFailed("无法解码图片：\(localImageURLs[index].lastPathComponent)")
            }
            image = img
        } else if chapter.format == .pdf, let url = resolvedLocalURL {
            guard let img = LocalArchiveService.renderPDFPage(at: url, index: index)?.normalizedUpImage() else {
                throw ProviderError.parsingFailed("PDF 第 \(index + 1) 页渲染失败")
            }
            image = img
        } else if (chapter.format == .cbr || chapter.format == .rar), let url = resolvedLocalURL {
            let name = rarEntryNames[index]
            let data = try LocalArchiveService.extractRARImage(at: url, entryName: name)
            guard let img = UIImage(data: data)?.normalizedUpImage() else {
                throw ProviderError.parsingFailed("RAR 页面解码失败：\(name)")
            }
            image = img
        } else if let zipArchive, index < zipEntries.count {
            let data = try await zipArchive.extractEntry(zipEntries[index])
            guard let img = UIImage(data: data)?.normalizedUpImage() else {
                throw ProviderError.parsingFailed("压缩包页面解码失败：\(zipEntries[index].fileName)")
            }
            rawBytesToCache = data
            image = img
        } else if chapter.format == .imageFolder && index < chapter.imageRefs.count {
            let ref = chapter.imageRefs[index]
            let data: Data
            if let baiduClient {
                data = try await baiduClient.fetchImageBytes(fsId: ref.fsId, path: ref.path, size: ref.size)
            } else if let webdavClient {
                data = try await webdavClient.fetchImageBytes(path: ref.path)
            } else {
                throw ProviderError.fileNotFound("未配置图集读取通道")
            }
            guard let img = UIImage(data: data)?.normalizedUpImage() else {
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
        let end = min(totalPagesCached - 1, currentIndex + max(1, ahead))
        guard currentIndex <= end else { return }
        for idx in (currentIndex + 1)...end {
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
                if let data = img.jpegData(compressionQuality: 0.90) {
                    try data.write(to: fileURL, options: .atomic)
                }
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
