import Foundation
import CoreGraphics

// MARK: - Source & Provider Types

enum SourceType: String, Codable, CaseIterable, Identifiable {
    case baiduNetdisk
    case webdav
    case opds
    case local

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .baiduNetdisk: return "百度网盘"
        case .webdav: return "WebDAV / NAS"
        case .opds: return "OPDS / Komga"
        case .local: return "本地书库"
        }
    }

    var systemImage: String {
        switch self {
        case .baiduNetdisk: return "cloud.fill"
        case .webdav: return "externaldrive.connected.to.line.below"
        case .opds: return "books.vertical.fill"
        case .local: return "folder.fill"
        }
    }
}

struct MangaSource: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var type: SourceType
    var baseURL: String
    var rootPath: String
    var username: String
    var baiduAppKey: String
    var baiduRedirectURI: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        type: SourceType,
        baseURL: String = "",
        rootPath: String = "/",
        username: String = "",
        baiduAppKey: String = "",
        baiduRedirectURI: String = "manul://baidu-oauth",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.baseURL = baseURL
        self.rootPath = rootPath
        self.username = username
        self.baiduAppKey = baiduAppKey
        self.baiduRedirectURI = baiduRedirectURI
        self.createdAt = createdAt
    }

    var normalizedBaseURL: String {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}

// MARK: - Remote Entries & File Recognition

struct RemoteEntry: Identifiable, Hashable, Codable {
    var id: String { "\(sourceID.uuidString)::\(path)::\(fsId ?? 0)" }
    let sourceID: UUID
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: Date?
    let fsId: Int64?
    let mimeType: String?
    let downloadURL: String?
    let isOPDSFeed: Bool

    init(
        sourceID: UUID,
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64 = 0,
        modifiedAt: Date? = nil,
        fsId: Int64? = nil,
        mimeType: String? = nil,
        downloadURL: String? = nil,
        isOPDSFeed: Bool = false
    ) {
        self.sourceID = sourceID
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.fsId = fsId
        self.mimeType = mimeType
        self.downloadURL = downloadURL
        self.isOPDSFeed = isOPDSFeed
    }

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var titleWithoutExtension: String {
        (name as NSString).deletingPathExtension
    }

    static let supportedArchiveExtensions: Set<String> = ["cbz", "zip", "epub", "cbr", "rar", "pdf"]
    static let supportedImageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "gif", "bmp", "avif"]

    var isArchiveFile: Bool {
        guard !isDirectory else { return false }
        if Self.supportedArchiveExtensions.contains(fileExtension) {
            return true
        }
        if let mime = mimeType?.lowercased() {
            return mime.contains("comicbook") || mime.contains("zip") || mime.contains("pdf") || mime.contains("epub") || mime.contains("rar")
        }
        return false
    }

    var isImageFile: Bool {
        guard !isDirectory else { return false }
        if Self.supportedImageExtensions.contains(fileExtension) {
            return true
        }
        if let mime = mimeType?.lowercased(), mime.hasPrefix("image/") {
            return true
        }
        return false
    }

    var formattedSize: String {
        guard size > 0 else { return "" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    var archiveFormat: MangaFormat? {
        guard !isDirectory else { return nil }
        switch fileExtension {
        case "cbz": return .cbz
        case "zip": return .zip
        case "epub": return .epub
        case "cbr": return .cbr
        case "rar": return .rar
        case "pdf": return .pdf
        default:
            if let mime = mimeType?.lowercased() {
                if mime.contains("pdf") { return .pdf }
                if mime.contains("rar") || mime.contains("cbr") { return .cbr }
                if mime.contains("epub") { return .epub }
                if mime.contains("cbz") || mime.contains("zip") { return .cbz }
            }
            return nil
        }
    }
}

// MARK: - Manga Library Models

enum MangaFormat: String, Codable, CaseIterable, Hashable {
    case cbz
    case zip
    case epub
    case cbr
    case rar
    case pdf
    case imageFolder
    case demo

    var label: String {
        switch self {
        case .cbz: return "CBZ"
        case .zip: return "ZIP"
        case .epub: return "EPUB"
        case .cbr: return "CBR"
        case .rar: return "RAR"
        case .pdf: return "PDF"
        case .imageFolder: return "图集"
        case .demo: return "演示"
        }
    }

    var supportsRemoteRangeStreaming: Bool {
        switch self {
        case .cbz, .zip, .epub, .imageFolder, .pdf:
            return true
        case .cbr, .rar, .demo:
            return false
        }
    }
}

enum ReadingDirection: String, Codable, CaseIterable, Identifiable {
    case rightToLeft
    case leftToRight
    case verticalWebtoon

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rightToLeft: return "日漫右翻 (RTL)"
        case .leftToRight: return "国漫左翻 (LTR)"
        case .verticalWebtoon: return "条漫长图 (滚动)"
        }
    }

    var shortLabel: String {
        switch self {
        case .rightToLeft: return "右翻"
        case .leftToRight: return "左翻"
        case .verticalWebtoon: return "条漫"
        }
    }

    /// Return nil for taps, ambiguous diagonals and continuous scrolling.
    func pageTurn(translation: CGPoint, velocity: CGPoint) -> Bool? {
        guard isHorizontalPaged else { return nil }
        let horizontal = abs(translation.x) > abs(translation.y)
        let distance = horizontal ? translation.x : translation.y
        let cross = horizontal ? translation.y : translation.x
        let speed = horizontal ? velocity.x : velocity.y
        guard abs(distance) > abs(cross) * 1.2,
              abs(distance) >= 42 || (abs(distance) >= 18 && abs(speed) >= 420 && distance * speed > 0)
        else { return nil }
        if !horizontal { return distance < 0 }
        return self == .rightToLeft ? distance > 0 : distance < 0
    }

    var isHorizontalPaged: Bool {
        self != .verticalWebtoon
    }
}

struct RemoteImageRef: Codable, Hashable, Identifiable {
    var id: String { "\(path)::\(fsId ?? 0)" }
    let name: String
    let path: String
    let size: Int64
    let fsId: Int64?
    let downloadURL: String?
}

struct MangaChapter: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var format: MangaFormat
    var sourceType: SourceType
    var sourceID: UUID?
    var remotePath: String
    var remoteFsId: Int64?
    var remoteDownloadURL: String?
    var fileSize: Int64
    var localRelativePath: String?
    var localBookmarkData: Data?
    var totalPages: Int
    var imageRefs: [RemoteImageRef]
    var isDownloadedOffline: Bool
    var lastReadPage: Int
    var lastReadAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        format: MangaFormat,
        sourceType: SourceType,
        sourceID: UUID? = nil,
        remotePath: String,
        remoteFsId: Int64? = nil,
        remoteDownloadURL: String? = nil,
        fileSize: Int64 = 0,
        localRelativePath: String? = nil,
        localBookmarkData: Data? = nil,
        totalPages: Int = 0,
        imageRefs: [RemoteImageRef] = [],
        isDownloadedOffline: Bool = false,
        lastReadPage: Int = 0,
        lastReadAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.format = format
        self.sourceType = sourceType
        self.sourceID = sourceID
        self.remotePath = remotePath
        self.remoteFsId = remoteFsId
        self.remoteDownloadURL = remoteDownloadURL
        self.fileSize = fileSize
        self.localRelativePath = localRelativePath
        self.localBookmarkData = localBookmarkData
        self.totalPages = totalPages
        self.imageRefs = imageRefs
        self.isDownloadedOffline = isDownloadedOffline
        self.lastReadPage = lastReadPage
        self.lastReadAt = lastReadAt
    }

    var progressFraction: Double {
        guard totalPages > 0 else { return 0 }
        return min(1.0, max(0.0, Double(lastReadPage + 1) / Double(totalPages)))
    }

    var formattedSize: String {
        guard fileSize > 0 else { return "" }
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: fileSize)
    }
}

struct MangaBook: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var author: String
    var summary: String
    var tags: [String]
    var format: MangaFormat
    var sourceType: SourceType
    var sourceID: UUID?
    var spineHexColor: String
    var accentHexColor: String
    var coverImagePath: String?
    var coverRemotePath: String?
    var coverRemoteFsId: Int64?
    var totalPages: Int
    var preferredDirection: ReadingDirection
    var addedAt: Date
    var lastReadAt: Date?
    var currentChapterIndex: Int
    var chapters: [MangaChapter]
    var isDemo: Bool

    init(
        id: UUID = UUID(),
        title: String,
        author: String = "",
        summary: String = "",
        tags: [String] = [],
        format: MangaFormat,
        sourceType: SourceType,
        sourceID: UUID? = nil,
        spineHexColor: String = "#2B303A",
        accentHexColor: String = "#C9553E",
        coverImagePath: String? = nil,
        coverRemotePath: String? = nil,
        coverRemoteFsId: Int64? = nil,
        totalPages: Int = 120,
        preferredDirection: ReadingDirection = .rightToLeft,
        addedAt: Date = Date(),
        lastReadAt: Date? = nil,
        currentChapterIndex: Int = 0,
        chapters: [MangaChapter] = [],
        isDemo: Bool = false
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.summary = summary
        self.tags = tags
        self.format = format
        self.sourceType = sourceType
        self.sourceID = sourceID
        self.spineHexColor = spineHexColor
        self.accentHexColor = accentHexColor
        self.coverImagePath = coverImagePath
        self.coverRemotePath = coverRemotePath
        self.coverRemoteFsId = coverRemoteFsId
        self.totalPages = totalPages
        self.preferredDirection = preferredDirection
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.currentChapterIndex = currentChapterIndex
        self.chapters = chapters
        self.isDemo = isDemo
    }

    var activeChapter: MangaChapter? {
        guard !chapters.isEmpty else { return nil }
        let safeIdx = min(max(currentChapterIndex, 0), chapters.count - 1)
        return chapters[safeIdx]
    }

    var effectiveTotalPages: Int {
        let sum = chapters.reduce(0) { $0 + max(0, $1.totalPages) }
        return sum > 0 ? sum : max(16, totalPages)
    }

    var overallProgress: Double {
        guard !chapters.isEmpty else { return 0 }
        let idx = min(max(currentChapterIndex, 0), chapters.count - 1)
        let chapter = chapters[idx]
        if chapters.count == 1 {
            return chapter.progressFraction
        }
        return min(1.0, (Double(idx) + chapter.progressFraction) / Double(chapters.count))
    }

    /// Computes physical 3D spine width (points) scaled by actual total page count.
    var spineThicknessPoints: CGFloat {
        let raw = CGFloat(effectiveTotalPages) * 0.045
        return min(22, max(6, raw))
    }
}

struct ReadingProgress: Codable, Hashable {
    var bookID: UUID
    var chapterID: UUID
    var pageIndex: Int
    var totalPages: Int
    var updatedAt: Date
}

// MARK: - AI Models & Overlays

enum MangaEnhancePreset: String, Codable, CaseIterable, Identifiable {
    case off
    case vintageDenoise
    case bleachPaper
    case inkCrisp
    case customCoreML

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "原画直出"
        case .vintageDenoise: return "老漫去噪锐化"
        case .bleachPaper: return "泛黄纸底漂白"
        case .inkCrisp: return "强力墨线超清"
        case .customCoreML: return "CoreML 超分模型"
        }
    }

    var shortName: String {
        switch self {
        case .off: return "关闭"
        case .vintageDenoise: return "去噪"
        case .bleachPaper: return "漂白"
        case .inkCrisp: return "精锐"
        case .customCoreML: return "超分"
        }
    }
}

enum TranslationEngineMode: String, Codable, CaseIterable, Identifiable {
    case systemOffline
    case cloudLLM

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemOffline: return "iOS 18+ 本地离线翻译"
        case .cloudLLM: return "云端大模型漫画润色"
        }
    }
}

enum MangaSourceLanguage: String, Codable, CaseIterable, Identifiable {
    case japanese = "ja"
    case english = "en"
    case korean = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .japanese: return "日语 (日漫)"
        case .english: return "英语 (美漫)"
        case .korean: return "韩语 (韩漫)"
        }
    }

    var visionLanguages: [String] {
        switch self {
        case .japanese: return ["ja-JP", "en-US", "zh-Hans"]
        case .english: return ["en-US", "ja-JP"]
        case .korean: return ["ko-KR", "en-US", "ja-JP"]
        }
    }
}

/// Top-left origin normalized rectangle in [0, 1] x [0, 1].
struct PanelRect: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
    var readingOrder: Int

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    init(id: UUID = UUID(), rect: CGRect, readingOrder: Int) {
        self.id = id
        self.x = max(0, min(1, rect.origin.x))
        self.y = max(0, min(1, rect.origin.y))
        self.width = max(0.01, min(1 - self.x, rect.size.width))
        self.height = max(0.01, min(1 - self.y, rect.size.height))
        self.readingOrder = readingOrder
    }
}

struct BubbleOverlay: Identifiable, Hashable {
    let id: String
    /// Top-left normalized bounding box in [0, 1] x [0, 1]
    let normalizedRect: CGRect
    let rawText: String
    var translatedText: String
    let isVertical: Bool
    let isDarkBackground: Bool
    let backgroundRed: CGFloat
    let backgroundGreen: CGFloat
    let backgroundBlue: CGFloat
    let averageCharHeight: CGFloat
    var showOriginal: Bool = false

    var displayText: String {
        showOriginal ? rawText : translatedText
    }
}

enum ReaderAppearance: String, Codable, CaseIterable, Identifiable {
    case system
    case paperLight
    case darkStudy
    case warmSepia

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .paperLight: return "纸感浅色"
        case .darkStudy: return "夜间书房"
        case .warmSepia: return "暖纸护眼"
        }
    }
}

enum BookshelfLayoutMode: String, Codable, CaseIterable, Identifiable {
    case physicalSpines
    case coverGrid

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .physicalSpines: return "拟真书脊"
        case .coverGrid: return "极简封面"
        }
    }
}

// MARK: - Settings & Provider Errors

struct ReaderSettings: Codable, Equatable {
    var defaultDirection: ReadingDirection = .rightToLeft
    var dualPageInLandscape: Bool = true
    var firstPageSingleOffset: Bool = true
    var appearance: ReaderAppearance = .darkStudy
    var bookshelfLayout: BookshelfLayoutMode = .physicalSpines
    var enhancePreset: MangaEnhancePreset = .off
    var translationEngine: TranslationEngineMode = .systemOffline
    var sourceLanguage: MangaSourceLanguage = .japanese
    var targetLanguageCode: String = "zh-Hans"
    var aiTranslateBaseURL: String = "https://api.deepseek.com/v1"
    var aiTranslateModel: String = "deepseek-chat"
    var defaultBaiduAppKey: String = ""
    var prefetchPagesAhead: Int = 3
    var keepScreenAwake: Bool = true
    var tapZoneReversed: Bool = false
    var importedCoreMLModelName: String? = nil
    var hasImportedDemoBooks: Bool = false
}

enum ProviderError: LocalizedError {
    case invalidURL(String)
    case unauthorized(String)
    case httpError(Int, String)
    case fileNotFound(String)
    case apiError(Int, String)
    case parsingFailed(String)
    case rangeNotSupported(String)
    case unsupportedArchive(String)
    case decompressionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let msg): return "无效地址：\(msg)"
        case .unauthorized(let msg): return "认证失败：\(msg)"
        case .httpError(let code, let msg): return "HTTP \(code)：\(msg)"
        case .fileNotFound(let msg): return "未找到文件：\(msg)"
        case .apiError(let code, let msg): return "接口错误 (\(code))：\(msg)"
        case .parsingFailed(let msg): return "解析失败：\(msg)"
        case .rangeNotSupported(let msg): return "服务器不支持分片流式读取：\(msg)"
        case .unsupportedArchive(let msg): return "暂不支持的压缩包格式：\(msg)"
        case .decompressionFailed(let msg): return "解压页面失败：\(msg)"
        }
    }
}
