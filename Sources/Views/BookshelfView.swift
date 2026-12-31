import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BookshelfView: View {
    @EnvironmentObject private var store: BookshelfStore
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var searchText = ""
    @State private var selectedFilter: SourceFilter = .all
    @State private var showFileImporter = false
    @State private var selectedBookForDetail: MangaBook?

    enum SourceFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case baidu = "百度网盘"
        case remote = "NAS / OPDS"
        case local = "本地"

        var id: String { rawValue }
    }

    private var palette: ManulPalette {
        ManulPalette.palette(for: store.settings.appearance)
    }

    private var filteredBooks: [MangaBook] {
        store.books.filter { book in
            let matchesSearch = searchText.trimmingCharacters(in: .whitespaces).isEmpty
                || book.title.localizedCaseInsensitiveContains(searchText)
                || book.author.localizedCaseInsensitiveContains(searchText)
                || book.tags.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })

            let matchesFilter: Bool
            switch selectedFilter {
            case .all: matchesFilter = true
            case .baidu: matchesFilter = book.sourceType == .baiduNetdisk
            case .remote: matchesFilter = (book.sourceType == .webdav || book.sourceType == .opds)
            case .local: matchesFilter = (book.sourceType == .local)
            }
            return matchesSearch && matchesFilter
        }
    }

    private var continueBook: MangaBook? {
        store.books
            .filter { $0.lastReadAt != nil }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
            .first
    }

    private var itemsPerShelf: Int {
        sizeClass == .regular ? 5 : 3
    }

    private var shelfRows: [[MangaBook]] {
        let items = filteredBooks
        let strideSize = max(2, itemsPerShelf)
        return stride(from: 0, to: items.count, by: strideSize).map {
            Array(items[$0..<min($0 + strideSize, items.count)])
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if store.isScanning {
                    scanningStatusBanner
                } else if !store.sources.isEmpty && !store.books.contains(where: { !$0.isDemo && $0.sourceType != .local }) {
                    promptScanBanner
                }

                if let latest = continueBook, searchText.isEmpty && selectedFilter == .all {
                    continueReadingBanner(latest)
                }

                filterBar

                let visibleSources = store.pdfSources.filter { src in
                    selectedFilter == .all || (selectedFilter == .baidu && src.type == .baiduNetdisk)
                        || (selectedFilter == .remote && src.type == .webdav)
                }
                let showingCloudPDF = !visibleSources.isEmpty && store.books.contains { book in
                    !book.isDemo && book.chapters.contains { $0.format == .pdf }
                        && visibleSources.contains { $0.id == book.sourceID }
                }
                if showingCloudPDF {
                    CloudPDFSection(sources: visibleSources, search: searchText)
                }

                if filteredBooks.isEmpty {
                    if !showingCloudPDF { emptyShelfState }
                } else if store.settings.bookshelfLayout == .physicalSpines {
                    physicalBookshelfSection
                } else {
                    minimalCoverGridSection
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("书房")
        .refreshable { if !store.isScanning { await store.scanAllSources() } }
        .searchable(text: $searchText, prompt: "搜索漫画标题、作者或标签")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !store.sources.isEmpty {
                    Button {
                        Task { await store.scanAllSources() }
                    } label: {
                        if store.isScanning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.body)
                        }
                    }
                    .disabled(store.isScanning)
                    .accessibilityLabel("自动扫描网盘与书库漫画")
                }

                Menu {
                    Picker("书架视图", selection: $store.settings.bookshelfLayout) {
                        ForEach(BookshelfLayoutMode.allCases) { mode in
                            Label(mode.displayName, systemImage: mode == .physicalSpines ? "books.vertical" : "square.grid.2x2")
                                .tag(mode)
                        }
                    }
                    Divider()
                    if !store.sources.isEmpty {
                        Button {
                            Task { await store.scanAllSources() }
                        } label: {
                            Label("自动扫描网盘/书库漫画", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(store.isScanning)
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入本地漫画（CBZ/ZIP/PDF/RAR）", systemImage: "doc.badge.plus")
                    }
                    Button {
                        store.loadDemoBooks()
                    } label: {
                        Label("重新加载内置 AI 演示样刊", systemImage: "sparkles")
                    }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                }
            }
        }
        .onChange(of: store.settings.bookshelfLayout) { _, _ in
            store.saveSettings()
        }
        .navigationDestination(item: $selectedBookForDetail) { book in
            BookDetailView(bookID: book.id)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.supportedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task {
                    await store.importLocalFiles(urls)
                }
            }
        }
    }

    private static var supportedImportTypes: [UTType] {
        var types: [UTType] = [.zip, .pdf, .epub]
        for ext in ["cbz", "cbr", "rar"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        return types
    }

    // MARK: - Cloud Scanning Banners

    private var scanningStatusBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(palette.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("正在自动扫描网盘漫画…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text(store.scanStatusMessage.isEmpty ? "正在检索目录与聚合分卷..." : store.scanStatusMessage)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
            }
            Spacer()
            Button("停止") {
                store.cancelScan()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.accent)
        }
        .padding(14)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.subtleBorder, lineWidth: 1)
        )
    }

    private var promptScanBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.title2)
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("已连接云端书库")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text("点击自动扫描网盘内漫画压缩包、PDF 与图集文件夹")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            Button("自动扫描") {
                Task { await store.scanAllSources() }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
        }
        .padding(14)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.subtleBorder, lineWidth: 1)
        )
    }

    // MARK: - Continue Reading Card

    private func continueReadingBanner(_ book: MangaBook) -> some View {
        Button {
            store.openBook(book)
        } label: {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(hex: book.spineHexColor))
                    .frame(width: 52, height: 74)
                    .overlay {
                        if let path = book.coverImagePath, let img = UIImage(contentsOfFile: path) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 52, height: 74)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            Image(systemName: "book.closed.fill")
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }

                VStack(alignment: .leading, spacing: 5) {
                    Text("继续阅读")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Text(book.title)
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    if let ch = book.activeChapter {
                        Text("\(ch.title) · 第 \(ch.lastReadPage + 1) / \(max(1, ch.totalPages)) 页")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    ProgressView(value: book.overallProgress)
                        .tint(palette.accent)
                }

                Spacer()

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(palette.accent)
            }
            .padding(14)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(palette.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Filter Pills

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SourceFilter.allCases) { f in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedFilter = f
                        }
                    } label: {
                        Text(f.rawValue)
                            .font(.subheadline.weight(selectedFilter == f ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                selectedFilter == f ? palette.accent : palette.surface,
                                in: Capsule()
                            )
                            .foregroundStyle(selectedFilter == f ? .white : palette.primaryText)
                            .overlay(
                                Capsule().strokeBorder(palette.subtleBorder, lineWidth: selectedFilter == f ? 0 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Physical Spine Bookshelf View

    private var physicalBookshelfSection: some View {
        VStack(spacing: 28) {
            ForEach(Array(shelfRows.enumerated()), id: \.offset) { _, row in
                VStack(spacing: 0) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .bottom), count: itemsPerShelf),
                        alignment: .leading,
                        spacing: 16
                    ) {
                        ForEach(row) { book in
                            bookCell(book, showSpine: true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)

                    // Physical shelf ledge with subtle wood/mineral bevel & shadow
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [palette.shelfLedgeTop, palette.shelfLedgeBottom],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(height: 12)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.black.opacity(0.24), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(height: 10)
                    }
                }
            }
        }
    }

    // MARK: - Minimal Cover Grid

    private var minimalCoverGridSection: some View {
        let cols = [GridItem(.adaptive(minimum: sizeClass == .regular ? 156 : 112), spacing: 16, alignment: .top)]
        return LazyVGrid(columns: cols, spacing: 22) {
            ForEach(filteredBooks) { book in
                bookCell(book, showSpine: false)
            }
        }
    }

    private func bookCell(_ book: MangaBook, showSpine: Bool) -> some View {
        Button {
            selectedBookForDetail = book
        } label: {
            BookSpineCardView(book: book, palette: palette, showAsSpineView: showSpine)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                store.openBook(book)
            } label: {
                Label("立即阅读", systemImage: "book.pages")
            }
            Button {
                selectedBookForDetail = book
            } label: {
                Label("查看详情与分卷", systemImage: "info.circle")
            }
            Divider()
            Button(role: .destructive) {
                store.deleteBook(book)
            } label: {
                Label("从书架移除", systemImage: "trash")
            }
        }
        .task(id: book.id) {
            await store.loadCoverIfNeeded(for: book)
        }
    }

    private var emptyShelfState: some View {
        ContentUnavailableView {
            Label("书架空空如也", systemImage: "books.vertical")
        } description: {
            Text("可从「网盘与书库」直连百度网盘/WebDAV 免解压阅读，或点击右上角导入本地漫画。")
        } actions: {
            Button("导入本地漫画") {
                showFileImporter = true
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
        }
        .padding(.top, 40)
    }
}
