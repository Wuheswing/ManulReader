import SwiftUI

struct CloudBrowserView: View {
    @EnvironmentObject private var store: BookshelfStore
    let source: MangaSource
    let initialPath: String

    @State private var currentPath: String
    @State private var entries: [RemoteEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(source: MangaSource, initialPath: String) {
        self.source = source
        self.initialPath = initialPath
        self._currentPath = State(initialValue: initialPath.isEmpty ? "/" : initialPath)
    }

    private var palette: ManulPalette {
        ManulPalette.palette(for: store.settings.appearance)
    }

    private var currentFolderName: String {
        if currentPath == "/" || currentPath == source.normalizedBaseURL {
            return source.name
        }
        return (currentPath as NSString).lastPathComponent
    }

    private var imageEntries: [RemoteEntry] {
        entries.filter { $0.isImageFile }
    }

    private var archiveEntries: [RemoteEntry] {
        entries.filter { $0.isArchiveFile }
    }

    var body: some View {
        List {
            Section {
                Button {
                    Task { await store.scanSource(source, overrideRootPath: currentPath) }
                } label: {
                    HStack(spacing: 10) {
                        if store.isScanning {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .font(.title3)
                                .foregroundStyle(palette.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动扫描此目录及子目录全部漫画入书房")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.accent)
                            Text("自动识别压缩包与图片章节目录，并聚合为系列")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
                .disabled(store.isScanning)
            }

            if !imageEntries.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "photo.stack")
                            .font(.title2)
                            .foregroundStyle(palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("检测到 \(imageEntries.count) 张图片")
                                .font(.subheadline.weight(.semibold))
                            Text("可直接作为一话图集在线流式阅读")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button("阅读") {
                            store.openInstantImageFolder(
                                folderName: currentFolderName,
                                folderPath: currentPath,
                                imageEntries: imageEntries,
                                source: source
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                        .controlSize(.small)

                        Button("加入书架") {
                            store.addRemoteImageFolderToShelf(
                                folderName: currentFolderName,
                                folderPath: currentPath,
                                imageEntries: imageEntries,
                                source: source
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }

            if archiveEntries.count >= 2 {
                Section {
                    Button {
                        store.addRemoteSeriesFolderToShelf(
                            folderName: currentFolderName,
                            archives: archiveEntries,
                            source: source
                        )
                    } label: {
                        Label("将当前目录 \(archiveEntries.count) 卷聚合为系列加入书架", systemImage: "books.vertical.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.accent)
                    }
                }
            }

            if isLoading {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载目录...")
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            } else if let errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.subheadline)
                        Button("重试") {
                            Task { await loadDirectory() }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else if entries.isEmpty {
                ContentUnavailableView("当前目录为空", systemImage: "folder")
            } else {
                Section {
                    ForEach(entries) { item in
                        entryRow(item)
                    }
                } header: {
                    Text(source.type == .opds ? "OPDS 目录" : currentPath)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle(currentFolderName)
        .toolbar {
            if source.type == .baiduNetdisk || source.type == .webdav {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("设为漫画目录") {
                        guard var updated = store.source(for: source.id) else { return }
                        updated.rootPath = currentPath
                        store.upsertSource(updated)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadDirectory()
        }
        .task {
            if entries.isEmpty {
                await loadDirectory()
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ item: RemoteEntry) -> some View {
        if item.isDirectory {
            NavigationLink {
                CloudBrowserView(source: source, initialPath: item.path)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.isOPDSFeed ? "books.vertical.fill" : "folder.fill")
                        .foregroundStyle(palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.body)
                            .lineLimit(2)
                        if item.isOPDSFeed {
                            Text("目录订阅源")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
            }
            .contextMenu {
                Button {
                    Task { await store.scanSource(source, overrideRootPath: item.path) }
                } label: {
                    Label("自动扫描此文件夹入书架", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        } else if item.isArchiveFile {
            HStack(spacing: 12) {
                Button {
                    store.openInstantStream(entry: item, source: source)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.zipper")
                            .font(.title3)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                if let fmt = item.archiveFormat {
                                    Text(fmt.label)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(palette.accent)
                                    if fmt.supportsRemoteRangeStreaming {
                                        Text(fmt == .pdf ? "分段直读" : "免解压直读")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                    }
                                }
                                if !item.formattedSize.isEmpty {
                                    Text(item.formattedSize)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    store.addRemoteArchiveToShelf(entry: item, source: source)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                        .foregroundStyle(palette.accent)
                }
                .buttonStyle(.borderless)
            }
            .contextMenu {
                Button {
                    store.openInstantStream(entry: item, source: source)
                } label: {
                    Label("立即阅读", systemImage: "book.pages")
                }
                Button {
                    store.addRemoteArchiveToShelf(entry: item, source: source)
                } label: {
                    Label("加入书架", systemImage: "plus.rectangle.on.folder")
                }
            }
        } else {
            HStack(spacing: 12) {
                Image(systemName: item.isImageFile ? "photo" : "doc")
                    .foregroundStyle(palette.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                    if !item.formattedSize.isEmpty {
                        Text(item.formattedSize)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText.opacity(0.8))
                    }
                }
            }
        }
    }

    private func loadDirectory() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let result: [RemoteEntry]
            switch source.type {
            case .baiduNetdisk:
                result = try await BaiduNetdiskClient(source: source).listDirectory(at: currentPath)
            case .webdav:
                let pwd = KeychainHelper.password(for: source.id)
                result = try await WebDAVClient(source: source, password: pwd).listDirectory(at: currentPath)
            case .opds:
                let pwd = KeychainHelper.password(for: source.id)
                result = try await OPDSClient(source: source, password: pwd).listDirectory(at: currentPath)
            case .local:
                result = []
            }
            entries = result
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
