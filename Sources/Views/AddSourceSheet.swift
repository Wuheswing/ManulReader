import SwiftUI

struct AddSourceSheet: View {
    @EnvironmentObject private var store: BookshelfStore
    @Environment(\.dismiss) private var dismiss

    let editingSource: MangaSource?
    let defaultType: SourceType

    @State private var selectedType: SourceType = .baiduNetdisk

    // Baidu Netdisk
    @State private var baiduAuthMode: BaiduAuthMode = .directToken
    @State private var name = ""
    @State private var baiduAccessToken = ""
    @State private var baiduRefreshToken = ""
    @State private var baiduAppKey = ""
    @State private var baiduAppSecret = ""
    @State private var baiduRedirectURI = "manul://baidu-oauth"
    @State private var baiduRootPath = "/"

    // WebDAV & OPDS
    @State private var baseURL = "http://192.168.1.10:5244/dav"
    @State private var rootPath = "/"
    @State private var username = ""
    @State private var password = ""

    @State private var didPrefill = false
    @State private var isTesting = false
    @State private var isAuthorizing = false
    @State private var autoScanOnSave = true
    @State private var showFolderPicker = false
    @State private var pickerPreviewSource: MangaSource?
    @State private var statusFeedback: String?
    @State private var statusIsError = false

    enum BaiduAuthMode: String, CaseIterable, Identifiable {
        case directToken = "填入 Token"
        case oauthWeb = "OAuth 网页授权"
        var id: String { rawValue }
    }

    init(editingSource: MangaSource? = nil, defaultType: SourceType = .baiduNetdisk) {
        self.editingSource = editingSource
        self.defaultType = defaultType
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("数据源类型") {
                    Picker("类型", selection: $selectedType) {
                        Text("百度网盘").tag(SourceType.baiduNetdisk)
                        Text("WebDAV").tag(SourceType.webdav)
                        Text("OPDS / Komga").tag(SourceType.opds)
                    }
                    .pickerStyle(.segmented)
                    .disabled(editingSource != nil)
                }

                switch selectedType {
                case .baiduNetdisk:
                    baiduSection
                case .webdav:
                    webdavSection
                case .opds:
                    opdsSection
                case .local:
                    EmptyView()
                }

                if let statusFeedback {
                    Section("连接状态") {
                        Label(
                            statusFeedback,
                            systemImage: statusIsError ? "xmark.circle.fill" : "checkmark.circle.fill"
                        )
                        .foregroundStyle(statusIsError ? .red : .green)
                        .font(.subheadline)
                    }
                }

                Section {
                    Toggle("保存后自动扫描网盘漫画入书房", isOn: $autoScanOnSave)

                    if selectedType == .baiduNetdisk || selectedType == .webdav {
                        Button {
                            openRemoteFolderPicker()
                        } label: {
                            Label("浏览网盘选择起始漫画目录", systemImage: "folder.badge.gearshape")
                        }
                        .disabled(!canSave)
                    }

                    Button {
                        Task { await runConnectionTest() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                            Text(isTesting ? "正在测试连接..." : "测试连接")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isTesting || !canSave)
                }
            }
            .navigationTitle(editingSource == nil ? "添加数据源" : "编辑数据源")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { prefillIfNeeded() }
            .sheet(isPresented: $showFolderPicker) {
                if let preview = pickerPreviewSource {
                    RemoteFolderPickerSheet(
                        source: preview,
                        password: password,
                        baiduAccessToken: baiduAccessToken,
                        baiduRefreshToken: baiduRefreshToken,
                        baiduAppSecret: baiduAppSecret
                    ) { chosenPath in
                        if selectedType == .baiduNetdisk {
                            baiduRootPath = chosenPath
                        } else {
                            rootPath = chosenPath
                        }
                        statusFeedback = "已选定起始目录：\(chosenPath)"
                        statusIsError = false
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveSource() }
                        .fontWeight(.bold)
                        .disabled(!canSave)
                }
            }
        }
    }

    // MARK: - Baidu Section

    private var baiduSection: some View {
        Group {
            Section("基本信息") {
                TextField("显示名称（例如：我的百度漫画）", text: $name)
                TextField("起始目录（默认 /）", text: $baiduRootPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("授权方式", selection: $baiduAuthMode) {
                    ForEach(BaiduAuthMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            if baiduAuthMode == .directToken {
                Section {
                    SecureField("Access Token（必填）", text: $baiduAccessToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Refresh Token（可选，自动续期）", text: $baiduRefreshToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("AppKey（可选，配合自动续期）", text: $baiduAppKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("SecretKey（可选，配合自动续期）", text: $baiduAppSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("百度网盘 xpan Token 凭据")
                } footer: {
                    Text("支持直接填入百度开放平台 Access Token，所有凭据加密保存在系统 Keychain 中，翻页时自动通过 HTTP Range 分段读取网盘 PDF、CBZ、ZIP 漫画。")
                }
            } else {
                Section {
                    TextField("AppKey (Client ID)", text: $baiduAppKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("SecretKey (Client Secret)", text: $baiduAppSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("回调地址 (Redirect URI)", text: $baiduRedirectURI)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        Task { await startBaiduOAuth() }
                    } label: {
                        HStack {
                            if isAuthorizing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "person.badge.key.fill")
                            }
                            Text(isAuthorizing ? "等待百度授权..." : "拉起百度账号 OAuth 授权登录")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(baiduAppKey.isEmpty || baiduAppSecret.isEmpty || isAuthorizing)

                    if !baiduAccessToken.isEmpty {
                        Label("已获取 Access Token", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    }
                } header: {
                    Text("百度 OAuth 2.0 网页授权")
                } footer: {
                    Text("请在百度网盘开放平台应用的回调地址中加入 manul://baidu-oauth。")
                }
            }
        }
    }

    // MARK: - WebDAV Section

    private var webdavSection: some View {
        Section {
            TextField("显示名称（例如：家里 OpenList / NAS）", text: $name)
            TextField("WebDAV 地址（含 /dav 路径）", text: $baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("默认起始目录（默认 /）", text: $rootPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("用户名（可留空）", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("密码（安全存于系统钥匙串）", text: $password)
        } header: {
            Text("WebDAV 配置")
        } footer: {
            Text("适配 OpenList / AList / 群晖 / 飞牛 NAS。夸克、阿里等网盘挂载到 OpenList 后同样可通过此入口免解压直读。")
        }
    }

    // MARK: - OPDS Section

    private var opdsSection: some View {
        Section {
            TextField("显示名称（例如：Komga / Calibre 漫画库）", text: $name)
            TextField("OPDS Feed 地址（如 http://IP:25600/opds/v1.2/catalog）", text: $baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("用户名（可留空）", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("密码", text: $password)
        } header: {
            Text("OPDS / Komga / Kavita 配置")
        } footer: {
            Text("支持 Komga、Kavita 以及使用 HTTP Digest 摘要认证的 Calibre 书库。")
        }
    }

    // MARK: - Validation & Actions

    private var canSave: Bool {
        switch selectedType {
        case .baiduNetdisk:
            return !baiduAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .webdav, .opds:
            return !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .local:
            return false
        }
    }

    private func prefillIfNeeded() {
        guard !didPrefill else { return }
        didPrefill = true

        if let src = editingSource {
            selectedType = src.type
            name = src.name
            baseURL = src.baseURL
            rootPath = src.rootPath
            username = src.username
            password = KeychainHelper.password(for: src.id)
            baiduRootPath = src.rootPath
            baiduAppKey = src.baiduAppKey
            baiduRedirectURI = src.baiduRedirectURI
            baiduAccessToken = KeychainHelper.baiduAccessToken(for: src.id)
            baiduRefreshToken = KeychainHelper.baiduRefreshToken(for: src.id)
            baiduAppSecret = KeychainHelper.baiduAppSecret(for: src.id)
        } else {
            selectedType = defaultType
            if defaultType == .opds {
                baseURL = "http://192.168.1.10:25600/opds/v1.2/catalog"
            }
            if !store.settings.defaultBaiduAppKey.isEmpty {
                baiduAppKey = store.settings.defaultBaiduAppKey
            }
            let globalSecret = KeychainHelper.globalBaiduAppSecret()
            if !globalSecret.isEmpty {
                baiduAppSecret = globalSecret
            }
        }
    }

    private func buildTemporarySource(id: UUID = UUID()) -> MangaSource {
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch selectedType {
        case .baiduNetdisk:
            return MangaSource(
                id: id,
                name: displayName.isEmpty ? "我的百度网盘" : displayName,
                type: .baiduNetdisk,
                rootPath: baiduRootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/" : baiduRootPath,
                baiduAppKey: baiduAppKey.trimmingCharacters(in: .whitespacesAndNewlines),
                baiduRedirectURI: baiduRedirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        case .webdav:
            return MangaSource(
                id: id,
                name: displayName.isEmpty ? "WebDAV 书库" : displayName,
                type: .webdav,
                baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                rootPath: rootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/" : rootPath,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        case .opds:
            return MangaSource(
                id: id,
                name: displayName.isEmpty ? "OPDS 漫画服" : displayName,
                type: .opds,
                baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                rootPath: "/",
                username: username.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        case .local:
            return MangaSource(id: id, name: "本地", type: .local)
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        statusFeedback = nil
        defer { isTesting = false }

        let tempID = UUID()
        let tempSource = buildTemporarySource(id: tempID)
        defer { KeychainHelper.deleteCredentials(for: tempID) }

        do {
            let msg: String
            switch tempSource.type {
            case .baiduNetdisk:
                KeychainHelper.saveBaiduCredentials(
                    accessToken: baiduAccessToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    refreshToken: baiduRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    appSecret: baiduAppSecret.trimmingCharacters(in: .whitespacesAndNewlines),
                    sourceID: tempID
                )
                msg = try await BaiduNetdiskClient(source: tempSource).testConnection()
            case .webdav:
                msg = try await WebDAVClient(source: tempSource, password: password).testConnection()
            case .opds:
                msg = try await OPDSClient(source: tempSource, password: password).testConnection()
            case .local:
                msg = "本地可用"
            }
            statusFeedback = msg
            statusIsError = false
        } catch {
            statusFeedback = error.localizedDescription
            statusIsError = true
        }
    }

    private func startBaiduOAuth() async {
        isAuthorizing = true
        statusFeedback = nil
        defer { isAuthorizing = false }
        do {
            let token = try await BaiduOAuthManager.shared.authorize(
                appKey: baiduAppKey.trimmingCharacters(in: .whitespacesAndNewlines),
                appSecret: baiduAppSecret.trimmingCharacters(in: .whitespacesAndNewlines),
                redirectURI: baiduRedirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            baiduAccessToken = token.accessToken ?? ""
            if let refresh = token.refreshToken { baiduRefreshToken = refresh }
            statusFeedback = "百度 OAuth 授权成功，请点击右上角保存"
            statusIsError = false
        } catch {
            statusFeedback = error.localizedDescription
            statusIsError = true
        }
    }

    private func openRemoteFolderPicker() {
        pickerPreviewSource = buildTemporarySource(id: editingSource?.id ?? UUID())
        showFolderPicker = true
    }

    private func saveSource() {
        let srcID = editingSource?.id ?? UUID()
        let src = buildTemporarySource(id: srcID)
        store.upsertSource(
            src,
            password: password,
            baiduAccessToken: baiduAccessToken.trimmingCharacters(in: .whitespacesAndNewlines),
            baiduRefreshToken: baiduRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines),
            baiduAppSecret: baiduAppSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            autoScan: autoScanOnSave
        )
        dismiss()
    }
}

// MARK: - Remote Folder Picker Sheet

struct RemoteFolderPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let source: MangaSource
    let password: String
    let baiduAccessToken: String
    let baiduRefreshToken: String
    let baiduAppSecret: String
    let onSelect: (String) -> Void

    @State private var currentPath: String = "/"
    @State private var pathHistory: [String] = []
    @State private var folders: [RemoteEntry] = []
    @State private var isLoading = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onSelect(currentPath)
                        dismiss()
                    } label: {
                        Label("选定此目录：\(currentPath)", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color(hex: "#C9553E"))
                    }
                }

                if !pathHistory.isEmpty {
                    Section {
                        Button {
                            currentPath = pathHistory.removeLast()
                            Task { await loadFolders() }
                        } label: {
                            Label("返回上一级", systemImage: "arrow.up.left")
                        }
                    }
                }

                Section("子目录") {
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载目录...")
                        }
                    } else if let errorMsg {
                        Text(errorMsg).foregroundStyle(.red).font(.caption)
                    } else if folders.isEmpty {
                        Text("当前目录下没有子文件夹").foregroundStyle(.secondary).font(.subheadline)
                    } else {
                        ForEach(folders) { item in
                            Button {
                                pathHistory.append(currentPath)
                                currentPath = item.path
                                Task { await loadFolders() }
                            } label: {
                                Label(item.name, systemImage: "folder.fill")
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择漫画起始目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                currentPath = source.rootPath.isEmpty ? "/" : source.rootPath
                await loadFolders()
            }
        }
    }

    private func loadFolders() async {
        isLoading = true
        errorMsg = nil
        defer { isLoading = false }

        let tempID = UUID()
        var tempSource = source
        tempSource.id = tempID
        defer { KeychainHelper.deleteCredentials(for: tempID) }

        do {
            let entries: [RemoteEntry]
            if source.type == .baiduNetdisk {
                KeychainHelper.saveBaiduCredentials(
                    accessToken: baiduAccessToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    refreshToken: baiduRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    appSecret: baiduAppSecret.trimmingCharacters(in: .whitespacesAndNewlines),
                    sourceID: tempID
                )
                entries = try await BaiduNetdiskClient(source: tempSource).listDirectory(at: currentPath)
            } else {
                entries = try await WebDAVClient(source: tempSource, password: password).listDirectory(at: currentPath)
            }
            folders = entries.filter(\.isDirectory)
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}
