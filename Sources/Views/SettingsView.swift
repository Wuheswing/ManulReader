import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ManulBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: BookshelfStore
    @State private var globalBaiduSecret = ""
    @State private var aiAPIKey = ""
    @State private var didLoadSecrets = false
    @State private var cacheSizeText = "计算中..."
    @State private var showModelImporter = false
    @State private var showBackupExporter = false
    @State private var showBackupImporter = false
    @State private var exportDoc = ManulBackupDocument()

    private var palette: ManulPalette {
        ManulPalette.palette(for: store.settings.appearance)
    }

    var body: some View {
        Form {
            Section("阅读与美学") {
                Picker("主题风格", selection: $store.settings.appearance) {
                    ForEach(ReaderAppearance.allCases) { a in
                        Text(a.displayName).tag(a)
                    }
                }
                Picker("书架陈列样式", selection: $store.settings.bookshelfLayout) {
                    ForEach(BookshelfLayoutMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                Picker("默认翻页方向", selection: $store.settings.defaultDirection) {
                    ForEach(ReadingDirection.allCases) { d in
                        Text(d.displayName).tag(d)
                    }
                }
                Toggle("iPad 横屏自动双页拼合", isOn: $store.settings.dualPageInLandscape)
                Toggle("首页单页偏移（对齐跨页）", isOn: $store.settings.firstPageSingleOffset)
                Toggle("反转左右翻页点击热区", isOn: $store.settings.tapZoneReversed)
                Toggle("阅读时保持屏幕常亮", isOn: $store.settings.keepScreenAwake)
                Stepper("向后预读页数：\(store.settings.prefetchPagesAhead) 页", value: $store.settings.prefetchPagesAhead, in: 1...8)
            }

            Section {
                Picker("默认修复模式", selection: $store.settings.enhancePreset) {
                    ForEach(MangaEnhancePreset.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }

                HStack {
                    Text("外部 CoreML 超分模型")
                    Spacer()
                    Text(store.settings.importedCoreMLModelName ?? MangaEnhancerEngine.shared.importedModelDisplayName ?? "未导入（内置 GPU 修复）")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }

                Button {
                    showModelImporter = true
                } label: {
                    Label("导入 .mlmodel / .mlpackage（ANE 离线超分）", systemImage: "cpu")
                }

                if store.settings.importedCoreMLModelName != nil || MangaEnhancerEngine.shared.importedModelDisplayName != nil {
                    Button(role: .destructive) {
                        MangaEnhancerEngine.shared.removeCoreMLModel()
                        store.settings.importedCoreMLModelName = nil
                        store.saveSettings()
                        store.showToast("已移除自定义 CoreML 模型")
                    } label: {
                        Label("移除已导入的模型", systemImage: "trash")
                    }
                }
            } header: {
                Text("本地 AI 画质修复")
            } footer: {
                Text("内置老漫去噪、泛黄纸底漂白与墨线锐化基于 Metal/CoreImage 零网络运行；也可导入任意 waifu2x / Real-ESRGAN 的 CoreML 模型调度神经网络引擎推理。")
            }

            Section {
                Picker("翻译引擎", selection: $store.settings.translationEngine) {
                    ForEach(TranslationEngineMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Picker("生肉源语言", selection: $store.settings.sourceLanguage) {
                    ForEach(MangaSourceLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                TextField("目标语言代码（默认 zh-Hans）", text: $store.settings.targetLanguageCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("大模型 API Base URL（可选）", text: $store.settings.aiTranslateBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("模型名称（如 deepseek-chat）", text: $store.settings.aiTranslateModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("API Key（存系统钥匙串，可留空）", text: $aiAPIKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("生肉对话气泡原位翻译")
            } footer: {
                Text("默认采用 iOS 18+ 原生 Translation 框架纯离线运行（首次需按系统提示下载对应语言包）。填入 API Key 后可切换或自动回退至大模型进行更自然的漫画语境润色。")
            }

            Section {
                TextField("默认 AppKey (Client ID)", text: $store.settings.defaultBaiduAppKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("默认 SecretKey (Client Secret)", text: $globalBaiduSecret)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("百度网盘开放平台全局默认凭据")
            }

            Section {
                Button {
                    prepareExportBackup()
                } label: {
                    Label("导出配置备份文件（JSON）", systemImage: "square.and.arrow.up")
                }
                Button {
                    showBackupImporter = true
                } label: {
                    Label("从备份文件恢复配置", systemImage: "square.and.arrow.down")
                }
                Button {
                    if let data = try? store.exportBackupData(),
                       let str = String(data: data, encoding: .utf8) {
                        UIPasteboard.general.string = str
                        store.showToast("已复制配置备份码到剪贴板")
                    }
                } label: {
                    Label("复制配置备份码到剪贴板", systemImage: "doc.on.doc")
                }
                Button {
                    if let str = UIPasteboard.general.string,
                       let data = str.data(using: .utf8) {
                        do {
                            try store.importBackupData(data)
                        } catch {
                            store.showToast("剪贴板内容无效：\(error.localizedDescription)", isError: true)
                        }
                    }
                } label: {
                    Label("从剪贴板恢复配置", systemImage: "doc.on.clipboard")
                }
            } header: {
                Text("配置备份与跨版本迁移")
            }

            Section("缓存与内核状态") {
                LabeledContent("RAR / CBR 流式内核", value: LocalArchiveService.isRARSupported ? "已集成 (Unrar.swift)" : "轻量版未集成")
                LabeledContent("阅读页面缓存占用", value: cacheSizeText)
                Button(role: .destructive) {
                    store.clearPageCache()
                    cacheSizeText = store.pageCacheSizeFormatted()
                } label: {
                    Label("清理缓存", systemImage: "trash")
                }
            }

            Section("关于漫糯 Manul") {
                LabeledContent("版本", value: "1.0.0 (iOS / iPadOS 原生 SwiftUI)")
                LabeledContent("隐私", value: "无广告 · 零追踪 · 本地 AI 离线优先")
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("设置")
        .onAppear {
            if !didLoadSecrets {
                didLoadSecrets = true
                globalBaiduSecret = KeychainHelper.globalBaiduAppSecret()
                aiAPIKey = KeychainHelper.aiTranslateAPIKey()
            }
            cacheSizeText = store.pageCacheSizeFormatted()
        }
        .onChange(of: store.settings) { _, _ in store.saveSettings() }
        .onChange(of: globalBaiduSecret) { _, val in
            guard didLoadSecrets else { return }
            KeychainHelper.saveGlobalBaiduAppSecret(val)
            store.saveSettings()
        }
        .onChange(of: aiAPIKey) { _, val in
            guard didLoadSecrets else { return }
            KeychainHelper.saveAITranslateAPIKey(val)
            store.saveSettings()
        }
        .fileImporter(
            isPresented: $showModelImporter,
            allowedContentTypes: modelImportTypes,
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task {
                    do {
                        let name = try await MangaEnhancerEngine.shared.importCoreMLModel(from: url)
                        store.settings.importedCoreMLModelName = name
                        store.settings.enhancePreset = .customCoreML
                        store.saveSettings()
                        store.showToast("已编译并启用 CoreML 模型：\(name)")
                    } catch {
                        store.showToast("模型导入失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: exportDoc,
            contentType: .json,
            defaultFilename: "ManulReader-Backup"
        ) { result in
            if case .success = result {
                store.showToast("配置备份已导出")
            }
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    do {
                        try store.importBackupData(data)
                    } catch {
                        store.showToast("恢复失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
        }
    }

    private var modelImportTypes: [UTType] {
        var list: [UTType] = [.item, .folder]
        for ext in ["mlmodel", "mlpackage", "mlmodelc"] {
            if let t = UTType(filenameExtension: ext) {
                list.insert(t, at: 0)
            }
        }
        return list
    }

    private func prepareExportBackup() {
        if let data = try? store.exportBackupData() {
            exportDoc = ManulBackupDocument(data: data)
            showBackupExporter = true
        }
    }
}
