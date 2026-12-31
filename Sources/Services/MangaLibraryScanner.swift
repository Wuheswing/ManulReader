import Foundation
import UIKit

/// Automatic recursive manga discovery engine for Baidu Netdisk, WebDAV, and OPDS/Komga.
/// Discovers archives (`.cbz`, `.cbr`, `.zip`, `.rar`, `.pdf`, `.epub`) AND image-folder comics,
/// aggregating multi-chapter/multi-volume folders into clean series books automatically.
enum MangaLibraryScanner {
    private static let spinePalette: [(spine: String, accent: String)] = [
        ("#2B303A", "#C9553E"),
        ("#3B4236", "#C89B4B"),
        ("#4A3533", "#D87C64"),
        ("#2E3E4E", "#5FA2C9"),
        ("#52453A", "#D3A466"),
        ("#343040", "#9E7CC1"),
        ("#2F4541", "#5BB09C")
    ]

    private static let ignoredRootFolders: Set<String> = [
        "来自：iPhone", "来自:iPhone", "来自：iPad", "来自:iPad", "来自：Android",
        "我的相册", "相册备份", "手机备份", "DCIM", "Camera", "Screenshots", "截屏",
        "微信", "WeChat", "QQ", ".Trash", "@eaDir", "#recycle", "__MACOSX"
    ]

    private static let nonComicArchiveKeywords: [String] = [
        "installer", "setup", "driver", "firmware", "windows", "macos", "xcode", "android", "backup", "驱动", "安装包"
    ]

    static func scan(
        source: MangaSource,
        rootPathOverride: String? = nil,
        maxDepth: Int = 5,
        defaultDirection: ReadingDirection,
        onProgress: @escaping @Sendable (String, [MangaBook]) async -> Void
    ) async throws -> [MangaBook] {
        let rawRoot = rootPathOverride ?? (source.rootPath.isEmpty ? "/" : source.rootPath)
        let scanRoot = normalizePath(rawRoot)

        switch source.type {
        case .baiduNetdisk:
            let client = BaiduNetdiskClient(source: source)
            // Fast path: Baidu `xpan/multimedia?method=listall` (1,000 items/request, unlimited depth)
            do {
                let allFiles = try await client.listAllRecursiveEntries(in: scanRoot) { msg, _ in
                    await onProgress(msg, [])
                }
                if !allFiles.isEmpty {
                    let books = buildBooks(
                        from: allFiles,
                        source: source,
                        scanRoot: scanRoot,
                        defaultDirection: defaultDirection
                    )
                    await onProgress("极速扫描完成，共发现 \(books.count) 部漫画", books)
                    return books
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await onProgress("切换逐级安全扫描模式...", [])
            }

            // Fallback: polite throttled BFS using `listDirectory`
            return try await bfsScan(
                provider: client,
                source: source,
                scanRoot: scanRoot,
                maxDepth: maxDepth,
                delayNanoseconds: 200_000_000,
                defaultDirection: defaultDirection,
                onProgress: onProgress
            )

        case .webdav:
            let pwd = KeychainHelper.password(for: source.id)
            let client = WebDAVClient(source: source, password: pwd)
            return try await bfsScan(
                provider: client,
                source: source,
                scanRoot: scanRoot,
                maxDepth: maxDepth,
                delayNanoseconds: 40_000_000,
                defaultDirection: defaultDirection,
                onProgress: onProgress
            )

        case .opds:
            let pwd = KeychainHelper.password(for: source.id)
            let client = OPDSClient(source: source, password: pwd)
            return try await crawlOPDS(
                client: client,
                source: source,
                startURL: source.normalizedBaseURL,
                maxDepth: 3,
                defaultDirection: defaultDirection,
                onProgress: onProgress
            )

        case .local:
            return []
        }
    }

    // MARK: - BFS Fallback Scanner

    private static func bfsScan(
        provider: MangaSourceProvider,
        source: MangaSource,
        scanRoot: String,
        maxDepth: Int,
        delayNanoseconds: UInt64,
        defaultDirection: ReadingDirection,
        onProgress: @escaping @Sendable (String, [MangaBook]) async -> Void
    ) async throws -> [MangaBook] {
        var queue: [(path: String, depth: Int)] = [(scanRoot, 0)]
        var visited: Set<String> = [scanRoot]
        var collectedFiles: [RemoteEntry] = []
        var scannedFolders = 0
        var lastEmitCount = 0

        while !queue.isEmpty {
            try Task.checkCancellation()
            let (dir, depth) = queue.removeFirst()
            scannedFolders += 1

            let folderLabel = dir == "/" ? "根目录" : (dir as NSString).lastPathComponent
            await onProgress("正在扫描：\(folderLabel)（已遍历 \(scannedFolders) 个目录）...", [])

            let entries: [RemoteEntry]
            do {
                entries = try await provider.listDirectory(at: dir)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Skip unreadable folders without aborting entire scan
                continue
            }

            for entry in entries {
                if entry.isDirectory {
                    guard depth < maxDepth else { continue }
                    let childPath = normalizePath(entry.path)
                    if visited.contains(childPath) { continue }
                    if shouldIgnoreFolder(name: entry.name, isAtRoot: scanRoot == "/" && depth == 0) {
                        continue
                    }
                    visited.insert(childPath)
                    queue.append((childPath, depth + 1))
                } else if entry.isArchiveFile || entry.isImageFile {
                    collectedFiles.append(entry)
                }
            }

            if scannedFolders % 4 == 0 && collectedFiles.count != lastEmitCount {
                lastEmitCount = collectedFiles.count
                let partial = buildBooks(
                    from: collectedFiles,
                    source: source,
                    scanRoot: scanRoot,
                    defaultDirection: defaultDirection
                )
                await onProgress("正在扫描（已发现 \(partial.count) 部漫画）...", partial)
            }

            if delayNanoseconds > 0 && !queue.isEmpty {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
        }

        let finalBooks = buildBooks(
            from: collectedFiles,
            source: source,
            scanRoot: scanRoot,
            defaultDirection: defaultDirection
        )
        await onProgress("扫描完成，共发现 \(finalBooks.count) 部漫画", finalBooks)
        return finalBooks
    }

    // MARK: - OPDS Crawler

    private static func crawlOPDS(
        client: OPDSClient,
        source: MangaSource,
        startURL: String,
        maxDepth: Int,
        defaultDirection: ReadingDirection,
        onProgress: @escaping @Sendable (String, [MangaBook]) async -> Void
    ) async throws -> [MangaBook] {
        var queue: [(url: String, depth: Int)] = [(startURL, 0)]
        var visited: Set<String> = [startURL]
        var collectedArchives: [RemoteEntry] = []
        var feedsRead = 0

        while !queue.isEmpty && feedsRead < 40 {
            try Task.checkCancellation()
            let (url, depth) = queue.removeFirst()
            feedsRead += 1
            await onProgress("正在检索 OPDS 书库（第 \(feedsRead) 个目录）...", [])

            guard let entries = try? await client.listDirectory(at: url) else { continue }
            for entry in entries {
                if entry.isDirectory && depth < maxDepth {
                    if !visited.contains(entry.path) {
                        visited.insert(entry.path)
                        queue.append((entry.path, depth + 1))
                    }
                } else if entry.isArchiveFile {
                    collectedArchives.append(entry)
                }
            }
        }

        let books = buildBooks(
            from: collectedArchives,
            source: source,
            scanRoot: startURL,
            defaultDirection: defaultDirection
        )
        await onProgress("OPDS 扫描完成，共发现 \(books.count) 部漫画", books)
        return books
    }

    // MARK: - Smart Grouping & Aggregation

    static func buildBooks(
        from files: [RemoteEntry],
        source: MangaSource,
        scanRoot: String,
        defaultDirection: ReadingDirection
    ) -> [MangaBook] {
        let normRoot = normalizePath(scanRoot)
        let isRootScan = (normRoot == "/")

        // Filter out system/photo directories when scanning from "/"
        let filteredFiles = files.filter { entry in
            let normPath = normalizePath(entry.path)
            let parts = normPath.split(separator: "/").map(String.init)
            if isRootScan, let top = parts.first, ignoredRootFolders.contains(top) {
                return false
            }
            if parts.contains("__MACOSX") || parts.contains("@eaDir") || parts.contains("#recycle") {
                return false
            }
            if entry.name.hasPrefix("._") { return false }
            return true
        }

        var books: [MangaBook] = []

        // 1. Group archive files (.cbz/.cbr/.zip/.rar/.pdf/.epub)
        let archives = filteredFiles.filter { entry in
            guard entry.isArchiveFile else { return false }
            if isRootScan {
                let lower = entry.name.lowercased()
                if nonComicArchiveKeywords.contains(where: { lower.contains($0) }) {
                    return false
                }
            }
            return true
        }

        let archivesByParent = Dictionary(grouping: archives) { parentDirectory(of: $0.path) }
        for (parentDir, entries) in archivesByParent {
            let sorted = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if parentDir != normRoot {
                // Dedicated subfolder containing volumes/chapters -> aggregate into one series book
                let bookTitle = (parentDir as NSString).lastPathComponent
                let chapters = sorted.map { makeArchiveChapter(entry: $0, source: source) }
                books.append(makeBook(
                    title: bookTitle,
                    chapters: chapters,
                    source: source,
                    defaultDirection: defaultDirection
                ))
            } else {
                // Files directly inside scanRoot -> merge volumes sharing the same series prefix
                let groupedBySeries = Dictionary(grouping: sorted) { extractSeriesPrefix(from: $0.titleWithoutExtension) }
                for (prefix, group) in groupedBySeries {
                    if group.count >= 2 && !prefix.isEmpty {
                        let chapters = group.map { makeArchiveChapter(entry: $0, source: source) }
                        books.append(makeBook(
                            title: prefix,
                            chapters: chapters,
                            source: source,
                            defaultDirection: defaultDirection
                        ))
                    } else {
                        for item in group {
                            let ch = makeArchiveChapter(entry: item, source: source)
                            books.append(makeBook(
                                title: item.titleWithoutExtension,
                                chapters: [ch],
                                source: source,
                                defaultDirection: defaultDirection
                            ))
                        }
                    }
                }
            }
        }

        // 2. Group image-folder comics
        let images = filteredFiles.filter { $0.isImageFile }
        let imagesByDir = Dictionary(grouping: images) { parentDirectory(of: $0.path) }
        let minImagesPerFolder = isRootScan ? 3 : 1

        var validImageFolders: [(dirPath: String, dirName: String, parentDir: String, refs: [RemoteImageRef], totalSize: Int64)] = []
        for (dirPath, entries) in imagesByDir where entries.count >= minImagesPerFolder {
            let sorted = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let refs = sorted.map {
                RemoteImageRef(name: $0.name, path: $0.path, size: $0.size, fsId: $0.fsId, downloadURL: $0.downloadURL)
            }
            let totalSize = refs.reduce(0) { $0 + $1.size }
            let dirName = dirPath == "/" ? source.name : (dirPath as NSString).lastPathComponent
            let parentDir = parentDirectory(of: dirPath)
            validImageFolders.append((dirPath, dirName, parentDir, refs, totalSize))
        }

        // Group sibling chapter folders under a parent series directory
        var chapterGroupsBySeries: [String: [(dirPath: String, dirName: String, refs: [RemoteImageRef], totalSize: Int64)]] = [:]
        var standaloneFolders: [(dirPath: String, dirName: String, refs: [RemoteImageRef], totalSize: Int64)] = []

        let siblingCounts = Dictionary(grouping: validImageFolders, by: \.parentDir).mapValues(\.count)

        for folder in validImageFolders {
            let isSiblingSeries = (folder.parentDir != normRoot) && ((siblingCounts[folder.parentDir] ?? 0) >= 2 || looksLikeChapterFolderName(folder.dirName))
            let isRootChapterSeries = (folder.parentDir == normRoot && folder.dirPath != normRoot && looksLikeChapterFolderName(folder.dirName) && (siblingCounts[folder.parentDir] ?? 0) >= 2)

            if isSiblingSeries || isRootChapterSeries {
                chapterGroupsBySeries[folder.parentDir, default: []].append((folder.dirPath, folder.dirName, folder.refs, folder.totalSize))
            } else {
                standaloneFolders.append((folder.dirPath, folder.dirName, folder.refs, folder.totalSize))
            }
        }

        for (seriesDir, chFolders) in chapterGroupsBySeries {
            let sortedFolders = chFolders.sorted { $0.dirName.localizedStandardCompare($1.dirName) == .orderedAscending }
            let seriesTitle = seriesDir == "/" ? source.name : (seriesDir as NSString).lastPathComponent
            let chapters = sortedFolders.map { f in
                MangaChapter(
                    title: f.dirName,
                    format: .imageFolder,
                    sourceType: source.type,
                    sourceID: source.id,
                    remotePath: f.dirPath,
                    fileSize: f.totalSize,
                    totalPages: f.refs.count,
                    imageRefs: f.refs
                )
            }
            books.append(makeBook(
                title: seriesTitle,
                chapters: chapters,
                source: source,
                defaultDirection: defaultDirection
            ))
        }

        for f in standaloneFolders {
            let ch = MangaChapter(
                title: f.dirName,
                format: .imageFolder,
                sourceType: source.type,
                sourceID: source.id,
                remotePath: f.dirPath,
                fileSize: f.totalSize,
                totalPages: f.refs.count,
                imageRefs: f.refs
            )
            books.append(makeBook(
                title: f.dirName,
                chapters: [ch],
                source: source,
                defaultDirection: defaultDirection
            ))
        }

        return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    // MARK: - Helpers

    private static func makeArchiveChapter(entry: RemoteEntry, source: MangaSource) -> MangaChapter {
        MangaChapter(
            title: entry.titleWithoutExtension,
            format: entry.archiveFormat ?? .cbz,
            sourceType: source.type,
            sourceID: source.id,
            remotePath: entry.path,
            remoteFsId: entry.fsId,
            remoteDownloadURL: entry.downloadURL,
            fileSize: entry.size
        )
    }

    private static func makeBook(
        title: String,
        chapters: [MangaChapter],
        source: MangaSource,
        defaultDirection: ReadingDirection
    ) -> MangaBook {
        let palette = spinePalette[abs(title.hashValue) % spinePalette.count]
        let firstFormat = chapters.first?.format ?? .cbz
        let estPages: Int
        if firstFormat == .imageFolder {
            estPages = max(1, chapters.reduce(0) { $0 + $1.totalPages })
        } else {
            let totalBytes = chapters.reduce(Int64(0)) { $0 + $1.fileSize }
            estPages = max(24, Int(min(1800, max(24, totalBytes / (420 * 1024)))))
        }

        let summary: String
        if chapters.count > 1 {
            summary = "来自「\(source.name)」，共聚合 \(chapters.count) 话/卷。"
        } else if firstFormat.supportsRemoteRangeStreaming {
            summary = "来自「\(source.name)」，支持 HTTP Range 免解压流式直读。"
        } else {
            summary = "来自「\(source.name)」，点击阅读时自动流式缓冲 \(firstFormat.label) 归档。"
        }

        var tags = [source.type.displayName, firstFormat.label]
        if chapters.count > 1 {
            tags.append("\(chapters.count)卷")
        }

        return MangaBook(
            title: title,
            author: source.name,
            summary: summary,
            tags: tags,
            format: firstFormat,
            sourceType: source.type,
            sourceID: source.id,
            spineHexColor: palette.spine,
            accentHexColor: palette.accent,
            totalPages: estPages,
            preferredDirection: defaultDirection,
            chapters: chapters
        )
    }

    private static func normalizePath(_ path: String) -> String {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return "/" }
        if !p.hasPrefix("/") { p = "/" + p }
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    private static func parentDirectory(of path: String) -> String {
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return (path as NSString).deletingLastPathComponent
        }
        let norm = normalizePath(path)
        let parent = (norm as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : normalizePath(parent)
    }

    private static func shouldIgnoreFolder(name: String, isAtRoot: Bool) -> Bool {
        if name.hasPrefix(".") || name == "__MACOSX" || name == "@eaDir" || name == "#recycle" {
            return true
        }
        if isAtRoot && ignoredRootFolders.contains(name) {
            return true
        }
        return false
    }

    private static func looksLikeChapterFolderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        let patterns = [
            #"^第\s*\d+\s*[话話卷回集章节部篇]"#,
            #"^(?i)(ch|chap|chapter|vol|volume|ep|episode|part)[\s._\-]*\d+"#,
            #"^\d{1,4}(\s*[-~～]\s*\d{1,4})?$"#,
            #"^\[\d{1,4}\]"#
        ]
        for pattern in patterns {
            if trimmed.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func extractSeriesPrefix(from filename: String) -> String {
        var result = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixPatterns = [
            #"[\s._\-]*第\s*\d+(\.\d+)?\s*[话話卷回集章节部篇].*$"#,
            #"[\s._\-]*(?i)(vol|volume|ch|chapter|ep|v)[\s._\-]*\d+(\.\d+)?.*$"#,
            #"[\s._\-]*[\[\(（【]\d+(\.\d+)?[\]\)）】].*$"#,
            #"[\s._\-]+\d{1,4}$"#
        ]
        for p in suffixPatterns {
            if let range = result.range(of: p, options: .regularExpression) {
                let candidate = String(result[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ._-[]()（）"))
                if candidate.count >= 2 {
                    result = candidate
                    break
                }
            }
        }
        return result
    }
}

// MARK: - Throttled Remote Cover Thumbnail Loader

actor CoverThumbnailLoader {
    static let shared = CoverThumbnailLoader()

    private var inFlight: Set<UUID> = []
    private var failedIDs: Set<UUID> = []
    private var activeCount = 0
    private let maxConcurrent = 2

    func fetchCoverIfNeeded(for book: MangaBook, source: MangaSource?) async -> String? {
        if let existing = book.coverImagePath, FileManager.default.fileExists(atPath: existing) {
            return existing
        }
        guard !book.isDemo,
              let source,
              let firstChapter = book.chapters.first,
              !inFlight.contains(book.id),
              !failedIDs.contains(book.id) else {
            return nil
        }

        // Light throttle so scrolling a big bookshelf doesn't flood Baidu QPS
        while activeCount >= maxConcurrent {
            try? await Task.sleep(nanoseconds: 180_000_000)
        }

        inFlight.insert(book.id)
        activeCount += 1
        defer {
            inFlight.remove(book.id)
            activeCount = max(0, activeCount - 1)
        }

        do {
            let imageData: Data?
            switch firstChapter.format {
            case .imageFolder:
                imageData = try await fetchFirstImageFromFolder(chapter: firstChapter, source: source)
            case .cbz, .zip, .epub:
                imageData = try await fetchFirstImageFromRemoteZip(chapter: firstChapter, source: source)
            case .pdf:
                imageData = try await fetchFirstPageFromRemotePDF(chapter: firstChapter, source: source)
            default:
                imageData = nil
            }

            guard let data = imageData,
                  let thumb = LocalArchiveService.decodeNormalizedImage(from: data, maxPixelSize: 420),
                  let jpeg = thumb.jpegData(compressionQuality: 0.76) else {
                failedIDs.insert(book.id)
                return nil
            }

            let dest = LocalArchiveService.localBooksDirectory.appendingPathComponent("\(book.id.uuidString)_cover.jpg")
            try jpeg.write(to: dest, options: .atomic)
            try? await Task.sleep(nanoseconds: 150_000_000)
            return dest.path
        } catch {
            failedIDs.insert(book.id)
            return nil
        }
    }

    private func fetchFirstImageFromFolder(chapter: MangaChapter, source: MangaSource) async throws -> Data? {
        guard let firstRef = chapter.imageRefs.first else { return nil }
        switch source.type {
        case .baiduNetdisk:
            return try await BaiduNetdiskClient(source: source).fetchImageBytes(
                fsId: firstRef.fsId,
                path: firstRef.path,
                size: firstRef.size
            )
        case .webdav:
            let pwd = KeychainHelper.password(for: source.id)
            return try await WebDAVClient(source: source, password: pwd).fetchImageBytes(path: firstRef.path)
        default:
            return nil
        }
    }

    private func makeByteSource(chapter: MangaChapter, source: MangaSource) throws -> HTTPRangeByteSource? {
        switch source.type {
        case .baiduNetdisk:
            return BaiduNetdiskClient(source: source).makeRangeByteSource(
                fsId: chapter.remoteFsId,
                path: chapter.remotePath,
                knownSize: chapter.fileSize
            )
        case .webdav:
            let pwd = KeychainHelper.password(for: source.id)
            return try WebDAVClient(source: source, password: pwd).makeRangeByteSource(
                path: chapter.remotePath,
                knownSize: chapter.fileSize
            )
        case .opds:
            let pwd = KeychainHelper.password(for: source.id)
            guard let dl = chapter.remoteDownloadURL ?? (chapter.remotePath.hasPrefix("http") ? chapter.remotePath : nil) else {
                return nil
            }
            return try OPDSClient(source: source, password: pwd).makeRangeByteSource(
                downloadURLString: dl,
                knownSize: chapter.fileSize
            )
        case .local:
            return nil
        }
    }

    private func fetchFirstImageFromRemoteZip(chapter: MangaChapter, source: MangaSource) async throws -> Data? {
        guard let byteSource = try makeByteSource(chapter: chapter, source: source) else {
            return nil
        }
        let archive = StreamingZipArchive(source: byteSource)
        let entries = try await archive.imageEntries()
        guard let coverEntry = entries.first else { return nil }
        return try await archive.extractEntry(coverEntry)
    }

    private func fetchFirstPageFromRemotePDF(chapter: MangaChapter, source: MangaSource) async throws -> Data? {
        guard let byteSource = try makeByteSource(chapter: chapter, source: source) else {
            return nil
        }
        let totalLen = try await byteSource.totalLength
        let pdf = StreamingPDF(source: byteSource, length: totalLen)
        let cg = try await pdf.render(0)
        return UIImage(cgImage: cg, scale: 1.0, orientation: .up).jpegData(compressionQuality: 0.76)
    }
}
