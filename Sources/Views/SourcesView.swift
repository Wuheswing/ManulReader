import SwiftUI

struct SourcesView: View {
    @EnvironmentObject private var store: BookshelfStore
    @State private var showAddSheet = false
    @State private var editingSource: MangaSource?
    @State private var preselectedAddType: SourceType = .baiduNetdisk

    private var palette: ManulPalette {
        ManulPalette.palette(for: store.settings.appearance)
    }

    var body: some View {
        List {
            if store.sources.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("推荐优先接入百度网盘", systemImage: "cloud.fill")
                            .font(.headline)
                            .foregroundStyle(palette.accent)
                        Text("填入 Access Token 或拉起百度 OAuth 授权，即可直接浏览网盘目录，书房会自动查找起始目录及子目录中的 PDF，支持分段阅读 PDF、CBZ、ZIP。")
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryText)
                        HStack(spacing: 12) {
                            Button {
                                preselectedAddType = .baiduNetdisk
                                editingSource = nil
                                showAddSheet = true
                            } label: {
                                Label("连接百度网盘", systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)

                            Button {
                                preselectedAddType = .webdav
                                editingSource = nil
                                showAddSheet = true
                            } label: {
                                Text("WebDAV / OPDS")
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 8)
                }
            } else {
                if store.isScanning {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(store.scanStatusMessage.isEmpty ? "正在自动扫描网盘漫画..." : store.scanStatusMessage)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                            Spacer()
                            Button("停止") { store.cancelScan() }
                                .font(.caption)
                        }
                    }
                } else {
                    Section {
                        Button {
                            Task { await store.scanAllSources() }
                        } label: {
                            Label("一键自动扫描全部网盘与书库漫画入书房", systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.accent)
                        }
                    }
                }

                Section("已连接数据源") {
                    ForEach(store.sources) { src in
                        NavigationLink {
                            CloudBrowserView(source: src, initialPath: src.type == .opds ? src.normalizedBaseURL : src.rootPath)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: src.type.systemImage)
                                    .font(.title3)
                                    .foregroundStyle(src.type == .baiduNetdisk ? palette.accent : .blue)
                                    .frame(width: 34, height: 34)
                                    .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(src.name)
                                        .font(.headline)
                                    Text(subtitle(for: src))
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Button {
                                    Task { await store.scanSource(src) }
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.body)
                                        .foregroundStyle(palette.accent)
                                }
                                .buttonStyle(.borderless)
                                .disabled(store.isScanning)
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                Task { await store.scanSource(src) }
                            } label: {
                                Label("自动扫描", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .tint(palette.accent)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.removeSource(src)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                editingSource = src
                                showAddSheet = true
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }

            Section {
                Text("• 百度网盘：支持 Token 直填与 OAuth 2.0 授权，302 CDN 重定向保留 Range 分片。\n• WebDAV：适配 OpenList / AList / 群晖 / 飞牛 NAS（可将夸克、阿里等其他网盘挂载为 WebDAV 后免解压直读）。\n• OPDS / Komga：原生支持 Calibre HTTP Digest 摘要认证与 Basic 认证。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } header: {
                Text("支持的免解压流式协议")
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("网盘与书库")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    preselectedAddType = .baiduNetdisk
                    editingSource = nil
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddSourceSheet(editingSource: editingSource, defaultType: preselectedAddType)
                .environmentObject(store)
        }
    }

    private func subtitle(for src: MangaSource) -> String {
        switch src.type {
        case .baiduNetdisk: return "百度网盘 · 起始目录 \(src.rootPath)"
        case .webdav: return "WebDAV · \(src.normalizedBaseURL)"
        case .opds: return "OPDS / Komga · \(src.normalizedBaseURL)"
        case .local: return "本地文件夹"
        }
    }
}
