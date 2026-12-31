import SwiftUI

struct CloudPDFSection: View {
    @EnvironmentObject private var store: BookshelfStore
    let sources: [MangaSource]
    let search: String
    @State private var visibleCount = 5

    private var matches: [RemoteEntry] {
        var seen = Set<String>()
        var files: [RemoteEntry] = []
        for book in store.books {
            guard let source = sources.first(where: { $0.id == book.sourceID }) else { continue }
            let root = "/" + source.rootPath.split(separator: "/").joined(separator: "/")
            for chapter in book.chapters where chapter.format == .pdf {
                let path = chapter.remotePath
                guard root == "/" || path.hasPrefix(root + "/") else { continue }
                guard search.isEmpty || path.localizedCaseInsensitiveContains(search) else { continue }
                guard seen.insert(source.id.uuidString + path).inserted else { continue }
                files.append(RemoteEntry(sourceID: source.id, name: (path as NSString).lastPathComponent,
                                         path: path, isDirectory: false, size: chapter.fileSize, fsId: chapter.remoteFsId))
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    var body: some View {
        let results = matches
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("网盘 PDF · \(results.count)", systemImage: "icloud")
                    .font(.headline)
                Spacer()
                if store.isScanning {
                    ProgressView()
                    Button("停止") { store.cancelScan() }
                } else {
                    Button { Task { await store.scanAllSources() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.accessibilityLabel("重新扫描网盘")
                }
            }
            if store.isScanning {
                Text(store.scanStatusMessage).font(.caption).foregroundStyle(.secondary)
            } else if results.isEmpty {
                Text("未找到匹配的 PDF，可在网盘目录中指定漫画文件夹。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(results.prefix(visibleCount)) { file in
                if let source = store.source(for: file.sourceID) {
                    Button { store.openInstantStream(entry: file, source: source) } label: {
                        HStack {
                            Image(systemName: "doc.richtext")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(file.titleWithoutExtension).lineLimit(2)
                                Text(source.name + " · " + (file.path as NSString).deletingLastPathComponent)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(file.formattedSize).font(.caption)
                            Image(systemName: "book.pages")
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if results.count > visibleCount {
                Button("显示更多 PDF") { visibleCount += 30 }.font(.subheadline)
            }
        }
        .padding(14)
        .background(ManulPalette.palette(for: store.settings.appearance).surface, in: RoundedRectangle(cornerRadius: 14))
    }
}

extension BookshelfStore {
    var pdfSources: [MangaSource] {
        sources.filter { $0.type == .baiduNetdisk || $0.type == .webdav }
    }
}
