import Foundation
import SwiftUI
import UIKit

struct ActiveReadingContext: Identifiable, Hashable {
    let id = UUID()
    let book: MangaBook
    let chapter: MangaChapter
    let source: MangaSource?
}

struct ManulConfigBackup: Codable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var settings: ReaderSettings
    var sources: [MangaSource]
    var books: [MangaBook]
    var sourceSecrets: [String: SourceSecretBundle]
    var globalBaiduAppSecret: String
    var aiTranslateAPIKey: String

    struct SourceSecretBundle: Codable {
        var password: String
        var baiduAccessToken: String
        var baiduRefreshToken: String
        var baiduAppSecret: String
    }
}

@MainActor
final class BookshelfStore: ObservableObject {
    @Published var books: [MangaBook] = []
    @Published var sources: [MangaSource] = []
    @Published var settings: ReaderSettings = ReaderSettings()
    @Published var activeReading: ActiveReadingContext?
    @Published var toastMessage: String?
    @Published var toastIsError: Bool = false
    @Published var offlineDownloadProgress: [UUID: (done: Int, total: Int)] = [:]
    @Published var isScanning: Bool = false
    @Published var scanStatusMessage: String = ""
    @Published var scannedFoundCount: Int = 0

    private var scanBatch = UUID()
    private var scanGeneration = UUID()
    private var activeScanTask: Task<Void, Never>?
    private let booksKey = "manul_books_v1"
    private let sourcesKey = "manul_sources_v1"
    private let settingsKey = "manul_settings_v1"

    private static let spinePalette: [(spine: String, accent: String)] = [
        ("#2B303A", "#C9553E"),
        ("#3B4236", "#C89B4B"),
        ("#4A3533", "#D87C64"),
        ("#2E3E4E", "#5FA2C9"),
        ("#52453A", "#D3A466"),
        ("#343040", "#9E7CC1"),
        ("#2F4541", "#5BB09C")
    ]

    init() {
        loadAllState()
        bootstrapFromVaultIfNeeded()
        bootstrapBundledDefaultsIfNeeded()
        if books.isEmpty && !settings.hasImportedDemoBooks {
            loadDemoBooks()
        }
        // Refresh configured cloud libraries even when older manually added books exist.
        if !sources.isEmpty {
            Task { [weak self] in
                await self?.scanAllSources()
            }
        }
    }

    // MARK: - Persistence

    private func loadAllState() {
        let decoder = JSONDecoder()
        if let data = UserDefaults.standard.data(forKey: booksKey),
           let decoded = try? decoder.decode([MangaBook].self, from: data) {
            books = decoded
        }
        if let data = UserDefaults.standard.data(forKey: sourcesKey),
           let decoded = try? decoder.decode([MangaSource].self, from: data) {
            sources = decoded
        }
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? decoder.decode(ReaderSettings.self, from: data) {
            settings = decoded
        }
    }

    func saveBooks() {
        if let data = try? JSONEncoder().encode(books) {
            UserDefaults.standard.set(data, forKey: booksKey)
        }
        syncConfigVault()
    }

    func saveSources() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: sourcesKey)
        }
        syncConfigVault()
    }

    func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
        syncConfigVault()
    }

    private func syncConfigVault() {
        guard let data = try? exportBackupData(),
              let str = String(data: data, encoding: .utf8) else {
            return
        }
        KeychainHelper.saveConfigVault(str)
    }

    private func bootstrapFromVaultIfNeeded() {
        // Recover sources/settings from Keychain vault after same-certificate reinstall
        guard sources.isEmpty,
              let json = KeychainHelper.readConfigVault(),
              let data = json.data(using: .utf8),
              let backup = try? JSONDecoder().decode(ManulConfigBackup.self, from: data) else {
            return
        }
        if !backup.sources.isEmpty {
            sources = backup.sources
            settings = backup.settings
            for (idStr, bundle) in backup.sourceSecrets {
                guard let sid = UUID(uuidString: idStr) else { continue }
                if !bundle.password.isEmpty { KeychainHelper.savePassword(bundle.password, sourceID: sid) }
                if !bundle.baiduAccessToken.isEmpty {
                    KeychainHelper.saveBaiduCredentials(
                        accessToken: bundle.baiduAccessToken,
                        refreshToken: bundle.baiduRefreshToken,
                        appSecret: bundle.baiduAppSecret,
                        sourceID: sid
                    )
                }
            }
            if !backup.globalBaiduAppSecret.isEmpty {
                KeychainHelper.saveGlobalBaiduAppSecret(backup.globalBaiduAppSecret)
            }
            if !backup.aiTranslateAPIKey.isEmpty {
                KeychainHelper.saveAITranslateAPIKey(backup.aiTranslateAPIKey)
            }
            if let sData = try? JSONEncoder().encode(sources) {
                UserDefaults.standard.set(sData, forKey: sourcesKey)
            }
            if let cfgData = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(cfgData, forKey: settingsKey)
            }
        }
    }

    private func bootstrapBundledDefaultsIfNeeded() {
        if settings.defaultBaiduAppKey.isEmpty && !BundledDefaults.baiduAppKey.isEmpty {
            settings.defaultBaiduAppKey = BundledDefaults.baiduAppKey
        }
        if KeychainHelper.globalBaiduAppSecret().isEmpty && !BundledDefaults.baiduAppSecret.isEmpty {
            KeychainHelper.saveGlobalBaiduAppSecret(BundledDefaults.baiduAppSecret)
        }
        if KeychainHelper.aiTranslateAPIKey().isEmpty && !BundledDefaults.aiTranslateAPIKey.isEmpty {
            KeychainHelper.saveAITranslateAPIKey(BundledDefaults.aiTranslateAPIKey)
        }
        if !BundledDefaults.aiTranslateBaseURL.isEmpty {
            settings.aiTranslateBaseURL = BundledDefaults.aiTranslateBaseURL
        }
        if !BundledDefaults.aiTranslateModel.isEmpty {
            settings.aiTranslateModel = BundledDefaults.aiTranslateModel
        }

        // Auto-create Baidu Netdisk source if pre-injected via GitHub Secrets
        if !sources.contains(where: { $0.type == .baiduNetdisk }) && !BundledDefaults.baiduAccessToken.isEmpty {
            let root = BundledDefaults.baiduRootPath.isEmpty ? "/" : BundledDefaults.baiduRootPath
            let src = MangaSource(
                name: "我的百度网盘",
                type: .baiduNetdisk,
                rootPath: root,
                baiduAppKey: BundledDefaults.baiduAppKey
            )
            KeychainHelper.saveBaiduCredentials(
                accessToken: BundledDefaults.baiduAccessToken,
                refreshToken: BundledDefaults.baiduRefreshToken,
                appSecret: BundledDefaults.baiduAppSecret,
                sourceID: src.id
            )
            sources.append(src)
            saveSources()
        }
    }

    // MARK: - Toast Helper

    func showToast(_ message: String, isError: Bool = false) {
        toastMessage = message
        toastIsError = isError
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    // MARK: - Demo Books

    func loadDemoBooks() {
        let demos = DemoMangaGenerator.ensureDemoBooksExist()
        for demo in demos {
            if !books.contains(where: { $0.id == demo.id }) {
                books.insert(demo, at: 0)
            }
        }
        settings.hasImportedDemoBooks = true
        saveSettings()
        saveBooks()
    }

    // MARK: - Sources Management

    func upsertSource(
        _ source: MangaSource,
        password: String = "",
        baiduAccessToken: String = "",
        baiduRefreshToken: String = "",
        baiduAppSecret: String = "",
        autoScan: Bool = true
    ) {
        if let idx = sources.firstIndex(where: { $0.id == source.id }) {
            sources[idx] = source
        } else {
            sources.append(source)
        }
        if source.type == .baiduNetdisk {
            if !baiduAccessToken.isEmpty {
                KeychainHelper.saveBaiduCredentials(
                    accessToken: baiduAccessToken,
                    refreshToken: baiduRefreshToken.isEmpty ? nil : baiduRefreshToken,
                    appSecret: baiduAppSecret.isEmpty ? nil : baiduAppSecret,
                    sourceID: source.id
                )
            } else if !baiduAppSecret.isEmpty {
                KeychainHelper.save(baiduAppSecret, forKey: "baidu_secret_\(source.id.uuidString)")
            }
        } else if !password.isEmpty {
            KeychainHelper.savePassword(password, sourceID: source.id)
        }
        saveSources()
        showToast("已保存数据源：\(source.name)\(autoScan ? "，正在自动扫描漫画..." : "")")
        if autoScan && source.type != .local {
            Task { [weak self] in
                await self?.scanSource(source)
            }
        }
    }

    // MARK: - Automatic Cloud Library Scanning & Cover Thumbnails

    func cancelScan() {
        scanBatch = UUID()
        scanGeneration = UUID()
        activeScanTask?.cancel()
        activeScanTask = nil
        isScanning = false
        scanStatusMessage = "已停止扫描"
    }

    func scanAllSources() async {
        let targets = sources.filter { $0.type != .local }
        guard !targets.isEmpty else { return }
        let batch = UUID()
        scanBatch = batch
        for src in targets {
            guard scanBatch == batch, !Task.isCancelled else { break }
            await scanSource(src, batch: batch)
        }
    }

    func scanSource(_ source: MangaSource, overrideRootPath: String? = nil, batch: UUID? = nil) async {
        if batch == nil { scanBatch = UUID() }
        guard source.type != .local else { return }
        if isScanning {
            activeScanTask?.cancel()
        }

        let generation = UUID()
        scanGeneration = generation
        isScanning = true
        scannedFoundCount = 0
        let rootLabel = overrideRootPath ?? (source.rootPath.isEmpty ? "/" : source.rootPath)
        scanStatusMessage = "正在扫描「\(source.name)」(\(rootLabel))..."

        let direction = settings.defaultDirection
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let discovered = try await MangaLibraryScanner.scan(
                    source: source,
                    rootPathOverride: overrideRootPath,
                    maxDepth: 5,
                    defaultDirection: direction
                ) { [weak self] msg, partialBooks in
                    await MainActor.run {
                        guard let self, self.scanGeneration == generation else { return }
                        self.scanStatusMessage = msg
                        if !partialBooks.isEmpty {
                            self.scannedFoundCount = partialBooks.count
                            self.mergeScannedBooks(partialBooks, sourceID: source.id)
                        }
                    }
                }
                await MainActor.run {
                    guard self.scanGeneration == generation else { return }
                    self.mergeScannedBooks(discovered, sourceID: source.id)
                    self.isScanning = false
                    self.scanStatusMessage = ""
                    if discovered.isEmpty {
                        self.showToast("在「\(source.name)」\(rootLabel) 下未发现漫画文件，可在目录中手动指定漫画文件夹", isError: true)
                    } else {
                        self.showToast("已从「\(source.name)」自动读取 \(discovered.count) 部漫画")
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard self.scanGeneration == generation else { return }
                    self.isScanning = false
                    self.scanStatusMessage = ""
                }
            } catch {
                await MainActor.run {
                    guard self.scanGeneration == generation else { return }
                    self.isScanning = false
                    self.scanStatusMessage = ""
                    self.showToast("扫描「\(source.name)」失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
        activeScanTask = task
        await task.value
        if activeScanTask == task {
            activeScanTask = nil
        }
    }

    private func mergeScannedBooks(_ discovered: [MangaBook], sourceID: UUID) {
        guard !discovered.isEmpty else { return }
        var updated = books

        for incoming in discovered {
            let incomingPaths = Set(incoming.chapters.map(\.remotePath))
            if let existingIdx = updated.firstIndex(where: { existing in
                guard existing.sourceID == sourceID else { return false }
                let existingPaths = Set(existing.chapters.map(\.remotePath))
                return !existingPaths.isDisjoint(with: incomingPaths)
            }) {
                var merged = updated[existingIdx]
                // Merge chapter progress & metadata safely
                var chaptersByPath = Dictionary(merged.chapters.map { ($0.remotePath, $0) }, uniquingKeysWith: { first, _ in first })
                var mergedChapters: [MangaChapter] = []
                for incCh in incoming.chapters {
                    if var oldCh = chaptersByPath[incCh.remotePath] {
                        oldCh.remoteFsId = incCh.remoteFsId ?? oldCh.remoteFsId
                        oldCh.fileSize = incCh.fileSize > 0 ? incCh.fileSize : oldCh.fileSize
                        if !incCh.imageRefs.isEmpty {
                            oldCh.imageRefs = incCh.imageRefs
                            oldCh.totalPages = incCh.totalPages
                        }
                        mergedChapters.append(oldCh)
                        chaptersByPath.removeValue(forKey: incCh.remotePath)
                    } else {
                        mergedChapters.append(incCh)
                    }
                }
                // Partial scans must not drop existing volumes or reset the current chapter.
                let currentID = merged.activeChapter?.id
                mergedChapters.append(contentsOf: merged.chapters.filter { !incomingPaths.contains($0.remotePath) })
                merged.chapters = mergedChapters
                merged.currentChapterIndex = mergedChapters.firstIndex { $0.id == currentID } ?? 0
                merged.totalPages = merged.effectiveTotalPages
                updated[existingIdx] = merged
            } else {
                updated.append(incoming)
            }
        }

        // Keep real cloud/local books ahead of built-in demo samples
        let realBooks = updated.filter { !$0.isDemo }
        let demoBooks = updated.filter { $0.isDemo }
        books = realBooks + demoBooks
        saveBooks()
    }

    func loadCoverIfNeeded(for book: MangaBook) async {
        guard !book.isDemo, book.sourceType != .local else { return }
        if let existing = book.coverImagePath, FileManager.default.fileExists(atPath: existing) {
            return
        }
        let src = source(for: book.sourceID)
        guard let savedPath = await CoverThumbnailLoader.shared.fetchCoverIfNeeded(for: book, source: src) else {
            return
        }
        if let idx = books.firstIndex(where: { $0.id == book.id }) {
            books[idx].coverImagePath = savedPath
            saveBooks()
        }
    }

    func removeSource(_ source: MangaSource) {
        if isScanning { cancelScan() }
        sources.removeAll { $0.id == source.id }
        KeychainHelper.deleteCredentials(for: source.id)
        saveSources()
        showToast("已移除：\(source.name)")
    }

    func source(for id: UUID?) -> MangaSource? {
        guard let id else { return nil }
        return sources.first { $0.id == id }
    }

    // MARK: - Local File / Archive Import

    func importLocalFiles(_ urls: [URL]) async {
        var addedCount = 0
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }

            let ext = url.pathExtension.lowercased()
            let format: MangaFormat
            switch ext {
            case "cbz": format = .cbz
            case "zip": format = .zip
            case "epub": format = .epub
            case "cbr": format = .cbr
            case "rar": format = .rar
            case "pdf": format = .pdf
            default: continue
            }

            let fm = FileManager.default
            let destFileName = "\(UUID().uuidString.prefix(8))_\(url.lastPathComponent)"
            let destURL = LocalArchiveService.localBooksDirectory.appendingPathComponent(destFileName)

            do {
                try fm.copyItem(at: url, to: destURL)
                let attrs = try fm.attributesOfItem(atPath: destURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let title = url.deletingPathExtension().lastPathComponent
                let palette = Self.spinePalette[abs(title.hashValue) % Self.spinePalette.count]

                var pageCount = 0
                var coverPath: String?
                let tempChapter = MangaChapter(
                    title: title,
                    format: format,
                    sourceType: .local,
                    remotePath: destURL.path,
                    fileSize: size,
                    localRelativePath: "Books/\(destFileName)"
                )
                let session = ChapterPageSession(chapter: tempChapter, source: nil)
                if let count = (try? await session.prepare()) {
                    pageCount = count
                    if let firstImg = (try? await session.loadPage(at: 0)),
                       let data = firstImg.jpegData(compressionQuality: 0.78) {
                        let coverURL = LocalArchiveService.localBooksDirectory.appendingPathComponent("\(tempChapter.id.uuidString)_cover.jpg")
                        try? data.write(to: coverURL, options: .atomic)
                        coverPath = coverURL.path
                    }
                }

                var finalChapter = tempChapter
                finalChapter.totalPages = pageCount
                let book = MangaBook(
                    title: title,
                    author: "本地导入",
                    summary: "导入的 \(format.label) 本地漫画归档。",
                    tags: ["本地", format.label],
                    format: format,
                    sourceType: .local,
                    spineHexColor: palette.spine,
                    accentHexColor: palette.accent,
                    coverImagePath: coverPath,
                    totalPages: max(1, pageCount),
                    preferredDirection: settings.defaultDirection,
                    chapters: [finalChapter]
                )
                books.insert(book, at: 0)
                addedCount += 1
            } catch {
                showToast("导入 \(url.lastPathComponent) 失败：\(error.localizedDescription)", isError: true)
            }
        }
        if addedCount > 0 {
            saveBooks()
            showToast("成功导入 \(addedCount) 本漫画")
        }
    }

    // MARK: - Remote Shelf & Instant Stream

    func addRemoteArchiveToShelf(entry: RemoteEntry, source: MangaSource) {
        let format = entry.archiveFormat ?? .cbz
        let title = entry.titleWithoutExtension
        let palette = Self.spinePalette[abs(title.hashValue) % Self.spinePalette.count]

        if let existingIdx = books.firstIndex(where: {
            $0.sourceID == source.id && $0.chapters.contains(where: { $0.remotePath == entry.path })
        }) {
            books[existingIdx].lastReadAt = Date()
            saveBooks()
            showToast("《\(title)》已在书架中")
            return
        }

        let chapter = MangaChapter(
            title: title,
            format: format,
            sourceType: source.type,
            sourceID: source.id,
            remotePath: entry.path,
            remoteFsId: entry.fsId,
            remoteDownloadURL: entry.downloadURL,
            fileSize: entry.size
        )

        let book = MangaBook(
            title: title,
            author: source.name,
            summary: format.supportsRemoteRangeStreaming
                ? "来自「\(source.name)」，支持 HTTP Range 分段阅读。"
                : "来自「\(source.name)」，点击详情页可离线缓存后阅读。",
            tags: [source.type.displayName, format.label],
            format: format,
            sourceType: source.type,
            sourceID: source.id,
            spineHexColor: palette.spine,
            accentHexColor: palette.accent,
            totalPages: max(24, Int(min(600, max(16, entry.size / (450 * 1024))))),
            preferredDirection: settings.defaultDirection,
            chapters: [chapter]
        )
        books.insert(book, at: 0)
        saveBooks()
        showToast("已加入书架：《\(title)》")
    }

    func addRemoteImageFolderToShelf(folderName: String, folderPath: String, imageEntries: [RemoteEntry], source: MangaSource) {
        let sorted = imageEntries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let refs = sorted.map {
            RemoteImageRef(name: $0.name, path: $0.path, size: $0.size, fsId: $0.fsId, downloadURL: $0.downloadURL)
        }
        let totalSize = refs.reduce(0) { $0 + $1.size }
        let palette = Self.spinePalette[abs(folderName.hashValue) % Self.spinePalette.count]

        let chapter = MangaChapter(
            title: folderName,
            format: .imageFolder,
            sourceType: source.type,
            sourceID: source.id,
            remotePath: folderPath,
            fileSize: totalSize,
            totalPages: refs.count,
            imageRefs: refs
        )
        let book = MangaBook(
            title: folderName,
            author: source.name,
            summary: "来自「\(source.name)」的在线图片目录，共 \(refs.count) 页，支持直接流式加载阅读。",
            tags: [source.type.displayName, "图集", "\(refs.count)页"],
            format: .imageFolder,
            sourceType: source.type,
            sourceID: source.id,
            spineHexColor: palette.spine,
            accentHexColor: palette.accent,
            totalPages: refs.count,
            preferredDirection: settings.defaultDirection,
            chapters: [chapter]
        )
        books.insert(book, at: 0)
        saveBooks()
        showToast("已加入图集：《\(folderName)》(\(refs.count) 页)")
    }

    func addRemoteSeriesFolderToShelf(folderName: String, archives: [RemoteEntry], source: MangaSource) {
        let sorted = archives.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let palette = Self.spinePalette[abs(folderName.hashValue) % Self.spinePalette.count]

        let chapters = sorted.map { entry in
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
        let book = MangaBook(
            title: folderName,
            author: source.name,
            summary: "包含 \(chapters.count) 话/卷漫画压缩包，均支持免解压流式直读。",
            tags: [source.type.displayName, "系列", "\(chapters.count)卷"],
            format: chapters.first?.format ?? .cbz,
            sourceType: source.type,
            sourceID: source.id,
            spineHexColor: palette.spine,
            accentHexColor: palette.accent,
            totalPages: max(40, chapters.count * 120),
            preferredDirection: settings.defaultDirection,
            chapters: chapters
        )
        books.insert(book, at: 0)
        saveBooks()
        showToast("已聚合系列：《\(folderName)》(\(chapters.count) 卷)")
    }

    func openInstantStream(entry: RemoteEntry, source: MangaSource) {
        let format = entry.archiveFormat ?? .cbz
        let title = entry.titleWithoutExtension
        let existingBook = books.first { $0.chapters.contains(where: { $0.remotePath == entry.path && $0.sourceID == source.id }) }
        if let book = existingBook, let chapter = book.chapters.first(where: { $0.remotePath == entry.path }) {
            activeReading = ActiveReadingContext(book: book, chapter: chapter, source: source)
            return
        }

        let chapter = MangaChapter(
            title: title,
            format: format,
            sourceType: source.type,
            sourceID: source.id,
            remotePath: entry.path,
            remoteFsId: entry.fsId,
            remoteDownloadURL: entry.downloadURL,
            fileSize: entry.size
        )
        let book = MangaBook(
            title: title,
            author: source.name,
            format: format,
            sourceType: source.type,
            sourceID: source.id,
            totalPages: 120,
            preferredDirection: settings.defaultDirection,
            chapters: [chapter]
        )
        activeReading = ActiveReadingContext(book: book, chapter: chapter, source: source)
    }

    func openInstantImageFolder(folderName: String, folderPath: String, imageEntries: [RemoteEntry], source: MangaSource) {
        let sorted = imageEntries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let refs = sorted.map {
            RemoteImageRef(name: $0.name, path: $0.path, size: $0.size, fsId: $0.fsId, downloadURL: $0.downloadURL)
        }
        let chapter = MangaChapter(
            title: folderName,
            format: .imageFolder,
            sourceType: source.type,
            sourceID: source.id,
            remotePath: folderPath,
            fileSize: refs.reduce(0) { $0 + $1.size },
            totalPages: refs.count,
            imageRefs: refs
        )
        let book = MangaBook(
            title: folderName,
            author: source.name,
            format: .imageFolder,
            sourceType: source.type,
            sourceID: source.id,
            totalPages: refs.count,
            preferredDirection: settings.defaultDirection,
            chapters: [chapter]
        )
        activeReading = ActiveReadingContext(book: book, chapter: chapter, source: source)
    }

    func openBook(_ book: MangaBook, chapter: MangaChapter? = nil) {
        guard let target = chapter ?? book.activeChapter else { return }
        let src = source(for: target.sourceID ?? book.sourceID)
        activeReading = ActiveReadingContext(book: book, chapter: target, source: src)
    }

    func deleteBook(_ book: MangaBook) {
        books.removeAll { $0.id == book.id }
        saveBooks()
        showToast("已从书架移除：《\(book.title)》")
    }

    // MARK: - Reading Progress & Metadata Sync

    func updateProgress(bookID: UUID, chapterID: UUID, pageIndex: Int, totalPages: Int, coverImage: UIImage? = nil) {
        if let reading = activeReading, reading.book.id == bookID,
           reading.chapter.format == .pdf, reading.source != nil, coverImage != nil || pageIndex > 0,
           !books.contains(where: { $0.id == bookID }) {
            books.insert(reading.book, at: 0)
        }
        guard let bIdx = books.firstIndex(where: { $0.id == bookID }) else { return }
        guard let cIdx = books[bIdx].chapters.firstIndex(where: { $0.id == chapterID }) else { return }

        books[bIdx].currentChapterIndex = cIdx
        books[bIdx].lastReadAt = Date()
        books[bIdx].chapters[cIdx].lastReadPage = max(0, pageIndex)
        books[bIdx].chapters[cIdx].lastReadAt = Date()
        if totalPages > 0 {
            books[bIdx].chapters[cIdx].totalPages = totalPages
            books[bIdx].totalPages = books[bIdx].effectiveTotalPages
        }

        if books[bIdx].coverImagePath == nil, let coverImage,
           let data = coverImage.jpegData(compressionQuality: 0.72) {
            let coverURL = LocalArchiveService.localBooksDirectory.appendingPathComponent("\(bookID.uuidString)_cover.jpg")
            try? data.write(to: coverURL, options: .atomic)
            books[bIdx].coverImagePath = coverURL.path
        }

        saveBooks()
    }

    func updateBookDirection(bookID: UUID, direction: ReadingDirection) {
        guard let bIdx = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[bIdx].preferredDirection = direction
        saveBooks()
    }

    // MARK: - Offline Download

    func downloadChapterOffline(bookID: UUID, chapterID: UUID) async {
        guard let bIdx = books.firstIndex(where: { $0.id == bookID }),
              let cIdx = books[bIdx].chapters.firstIndex(where: { $0.id == chapterID }) else { return }
        let chapter = books[bIdx].chapters[cIdx]
        let src = source(for: chapter.sourceID ?? books[bIdx].sourceID)
        let session = ChapterPageSession(chapter: chapter, source: src)

        offlineDownloadProgress[chapterID] = (0, max(1, chapter.totalPages))
        do {
            _ = try await session.downloadAllPagesOffline { done, total in
                await MainActor.run {
                    self.offlineDownloadProgress[chapterID] = (done, total)
                }
            }
            if let bi = books.firstIndex(where: { $0.id == bookID }),
               let ci = books[bi].chapters.firstIndex(where: { $0.id == chapterID }) {
                books[bi].chapters[ci].isDownloadedOffline = true
                let finalCount = await session.pageCount()
                if finalCount > 0 {
                    books[bi].chapters[ci].totalPages = finalCount
                }
                saveBooks()
            }
            offlineDownloadProgress.removeValue(forKey: chapterID)
            showToast("已完成离线缓存：\(chapter.title)")
        } catch {
            offlineDownloadProgress.removeValue(forKey: chapterID)
            showToast("离线缓存失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Backup / Restore

    func exportBackupData() throws -> Data {
        var secrets: [String: ManulConfigBackup.SourceSecretBundle] = [:]
        for src in sources {
            secrets[src.id.uuidString] = .init(
                password: KeychainHelper.password(for: src.id),
                baiduAccessToken: KeychainHelper.baiduAccessToken(for: src.id),
                baiduRefreshToken: KeychainHelper.baiduRefreshToken(for: src.id),
                baiduAppSecret: KeychainHelper.baiduAppSecret(for: src.id)
            )
        }
        let backup = ManulConfigBackup(
            settings: settings,
            sources: sources,
            books: books.filter { !$0.isDemo },
            sourceSecrets: secrets,
            globalBaiduAppSecret: KeychainHelper.globalBaiduAppSecret(),
            aiTranslateAPIKey: KeychainHelper.aiTranslateAPIKey()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(backup)
    }

    func importBackupData(_ data: Data) throws {
        let backup = try JSONDecoder().decode(ManulConfigBackup.self, from: data)
        settings = backup.settings
        sources = backup.sources
        for (idStr, bundle) in backup.sourceSecrets {
            guard let sid = UUID(uuidString: idStr) else { continue }
            if !bundle.password.isEmpty { KeychainHelper.savePassword(bundle.password, sourceID: sid) }
            if !bundle.baiduAccessToken.isEmpty {
                KeychainHelper.saveBaiduCredentials(
                    accessToken: bundle.baiduAccessToken,
                    refreshToken: bundle.baiduRefreshToken,
                    appSecret: bundle.baiduAppSecret,
                    sourceID: sid
                )
            }
        }
        if !backup.globalBaiduAppSecret.isEmpty {
            KeychainHelper.saveGlobalBaiduAppSecret(backup.globalBaiduAppSecret)
        }
        if !backup.aiTranslateAPIKey.isEmpty {
            KeychainHelper.saveAITranslateAPIKey(backup.aiTranslateAPIKey)
        }
        for book in backup.books where !books.contains(where: { $0.id == book.id }) {
            books.append(book)
        }
        saveSettings()
        saveSources()
        saveBooks()
        showToast("已恢复 \(backup.sources.count) 个数据源及配置")
    }

    // MARK: - Cache Maintenance

    func clearPageCache() {
        PageMemoryCache.shared.removeAll()
        MangaEnhancerEngine.shared.clearCache()
        for dir in [LocalArchiveService.pageCacheDirectory, LocalArchiveService.archiveStreamCacheDirectory] {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files { try? FileManager.default.removeItem(at: f) }
            }
        }
        showToast("已清理阅读页面、流式归档与 AI 增强缓存")
    }

    func pageCacheSizeFormatted() -> String {
        let fm = FileManager.default
        var total: Int64 = 0
        for dir in [LocalArchiveService.pageCacheDirectory, LocalArchiveService.archiveStreamCacheDirectory] {
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
                continue
            }
            for case let url as URL in enumerator {
                if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                    total += Int64(size)
                }
            }
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
