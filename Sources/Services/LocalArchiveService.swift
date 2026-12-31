import Foundation
import UIKit
import PDFKit
import ImageIO

#if canImport(Unrar)
import Unrar
#endif

enum LocalArchiveService {
    // MARK: - Persistent Local Library Directory

    static var appSupportRoot: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let root = base.appendingPathComponent("ManulReader", isDirectory: true)
        if !fm.fileExists(atPath: root.path) {
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        return root
    }

    static var localBooksDirectory: URL {
        let dir = appSupportRoot.appendingPathComponent("Books", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static var demoBooksDirectory: URL {
        let dir = appSupportRoot.appendingPathComponent("DemoManga", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static var pageCacheDirectory: URL {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("ManulPageCache", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static var archiveStreamCacheDirectory: URL {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("ManulArchiveCache", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// Memory-safe downsampled image decoder using ImageIO to prevent Jetsam OOM crashes on huge raw scans.
    static func decodeNormalizedImage(from data: Data, maxPixelSize: CGFloat = 3200) -> UIImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: cg, scale: 1.0, orientation: .up)
            }
        }
        return UIImage(data: data)?.normalizedUpImage()
    }

    static var coreMLModelsDirectory: URL {
        let dir = appSupportRoot.appendingPathComponent("CoreMLModels", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - Security-Scoped Bookmarks

    static func createBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    static func resolveBookmark(_ data: Data) -> URL? {
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    // MARK: - PDF Rendering

    static func pdfPageCount(at url: URL) -> Int {
        guard let doc = PDFDocument(url: url) else { return 0 }
        return doc.pageCount
    }

    static func renderPDFPage(at url: URL, index: Int, maxDimension: CGFloat = 2200) -> UIImage? {
        guard let doc = PDFDocument(url: url),
              let page = doc.page(at: index) else {
            return nil
        }

        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(2.5, maxDimension / max(bounds.width, bounds.height))
        let targetSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: targetSize.height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
            page.draw(with: .mediaBox, to: cg)
        }
    }

    // MARK: - RAR / CBR Support (#if canImport(Unrar))

    static var isRARSupported: Bool {
        #if canImport(Unrar)
        return true
        #else
        return false
        #endif
    }

    static func rarImageEntryNames(at url: URL, password: String? = nil) throws -> [String] {
        #if canImport(Unrar)
        let archive = try Archive(fileURL: url, password: password)
        let entries = try archive.entries()
        let filtered = entries.filter { entry in
            guard !entry.directory else { return false }
            let normalized = entry.fileName.replacingOccurrences(of: "\\", with: "/")
            if normalized.contains("__MACOSX/") { return false }
            let base = (normalized as NSString).lastPathComponent
            if base.hasPrefix("._") || base.isEmpty { return false }
            let ext = (base as NSString).pathExtension.lowercased()
            return RemoteEntry.supportedImageExtensions.contains(ext)
        }
        return filtered
            .map(\.fileName)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #else
        throw ProviderError.unsupportedArchive("当前轻量版构建未包含 RAR/CBR 内核，请在 GitHub Actions 中选择 full 版本打包。")
        #endif
    }

    static func extractRARImage(at url: URL, entryName: String, password: String? = nil) throws -> Data {
        #if canImport(Unrar)
        let archive = try Archive(fileURL: url, password: password)
        let entries = try archive.entries()
        guard let matched = entries.first(where: { $0.fileName == entryName }) else {
            throw ProviderError.fileNotFound("RAR 内未找到页面：\(entryName)")
        }
        return try archive.extract(matched)
        #else
        throw ProviderError.unsupportedArchive("当前轻量版构建未包含 RAR/CBR 内核。")
        #endif
    }

    // MARK: - Local Image Folder

    static func listImageURLs(in folderURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return contents.filter { url in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard !isDir else { return false }
            return RemoteEntry.supportedImageExtensions.contains(url.pathExtension.lowercased())
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
