import Foundation
import AuthenticationServices
import UIKit

// MARK: - Provider Protocol

protocol MangaSourceProvider: Sendable {
    var source: MangaSource { get }
    func testConnection() async throws -> String
    func listDirectory(at path: String) async throws -> [RemoteEntry]
}

// MARK: - Baidu dlink Cache (20-minute TTL)

actor BaiduDlinkCache {
    static let shared = BaiduDlinkCache()

    private struct CachedLink {
        let dlink: String
        let fetchedAt: Date
    }

    private var entries: [String: CachedLink] = [:]
    private let ttl: TimeInterval = 20 * 60

    func get(sourceID: UUID, fsId: Int64) -> String? {
        let key = "\(sourceID.uuidString)::\(fsId)"
        guard let item = entries[key] else { return nil }
        if Date().timeIntervalSince(item.fetchedAt) > ttl {
            entries.removeValue(forKey: key)
            return nil
        }
        return item.dlink
    }

    func set(sourceID: UUID, fsId: Int64, dlink: String) {
        entries["\(sourceID.uuidString)::\(fsId)"] = CachedLink(dlink: dlink, fetchedAt: Date())
    }

    func invalidate(sourceID: UUID, fsId: Int64) {
        entries.removeValue(forKey: "\(sourceID.uuidString)::\(fsId)")
    }
}

// MARK: - Baidu Netdisk Official xpan Client

final class BaiduNetdiskClient: MangaSourceProvider, @unchecked Sendable {
    let source: MangaSource
    private let session: URLSession

    static let streamUserAgent = "pan.baidu.com"

    init(source: MangaSource, session: URLSession = .shared) {
        self.source = source
        self.session = session
    }

    private var currentAccessToken: String {
        KeychainHelper.baiduAccessToken(for: source.id)
    }

    func normalizePath(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        if !trimmed.hasPrefix("/") { trimmed = "/" + trimmed }
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    func testConnection() async throws -> String {
        let info = try await fetchUserInfo()
        let vipLabel: String
        switch info.vipType {
        case 2: vipLabel = "SVIP"
        case 1: vipLabel = "VIP"
        default: vipLabel = "普通用户"
        }
        return "已连接百度网盘：\(info.baiduName) (\(vipLabel))"
    }

    func fetchUserInfo() async throws -> BaiduUserInfo {
        let token = try await ensureValidAccessToken()
        var components = URLComponents(string: "https://pan.baidu.com/rest/2.0/xpan/nas")!
        components.queryItems = [
            URLQueryItem(name: "method", value: "uinfo"),
            URLQueryItem(name: "access_token", value: token)
        ]

        let data = try await performAuthorizedGET(url: components.url!)
        let decoded = try JSONDecoder().decode(BaiduUserInfoResponse.self, from: data)
        if let errno = decoded.errno, errno != 0 {
            throw mapBaiduError(errno: errno, errmsg: decoded.errmsg)
        }
        return BaiduUserInfo(
            baiduName: decoded.baiduName ?? decoded.netdiskName ?? "百度网盘用户",
            vipType: decoded.vipType ?? 0
        )
    }

    func listDirectory(at path: String) async throws -> [RemoteEntry] {
        let dir = normalizePath(path)
        var allItems: [RemoteEntry] = []
        var start = 0
        let limit = 1000

        while true {
            try Task.checkCancellation()
            let token = try await ensureValidAccessToken()
            var components = URLComponents(string: "https://pan.baidu.com/rest/2.0/xpan/file")!
            components.queryItems = [
                URLQueryItem(name: "method", value: "list"),
                URLQueryItem(name: "dir", value: dir),
                URLQueryItem(name: "order", value: "name"),
                URLQueryItem(name: "start", value: "\(start)"),
                URLQueryItem(name: "limit", value: "\(limit)"),
                URLQueryItem(name: "web", value: "web"),
                URLQueryItem(name: "access_token", value: token)
            ]

            let data = try await performAuthorizedGET(url: components.url!)
            let decoded = try JSONDecoder().decode(BaiduFileListResponse.self, from: data)
            if decoded.errno != 0 {
                throw mapBaiduError(errno: decoded.errno, errmsg: decoded.errmsg)
            }

            let batch = decoded.list ?? []
            for entry in batch {
                allItems.append(RemoteEntry(
                    sourceID: source.id,
                    name: entry.serverFilename,
                    path: entry.path,
                    isDirectory: entry.isdir == 1,
                    size: entry.size,
                    modifiedAt: Date(timeIntervalSince1970: TimeInterval(entry.serverMtime)),
                    fsId: entry.fsId,
                    mimeType: nil
                ))
            }

            if batch.count < limit {
                break
            }
            start += limit
        }

        return allItems.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Fast recursive scan using Baidu `xpan/multimedia?method=listall` (1,000 items/request, unlimited depth).
    func listAllRecursiveEntries(
        in rootPath: String,
        onProgress: (@Sendable (String, Int) async -> Void)? = nil
    ) async throws -> [RemoteEntry] {
        let dir = normalizePath(rootPath)
        var collected: [RemoteEntry] = []
        var cursor = 0
        let limit = 1000
        var page = 0

        while true {
            try Task.checkCancellation()
            page += 1
            await onProgress?("正在极速扫描百度网盘（第 \(page) 页，已遍历 \(collected.count) 个文件）...", collected.count)

            let token = try await ensureValidAccessToken()
            var components = URLComponents(string: "https://pan.baidu.com/rest/2.0/xpan/multimedia")!
            components.queryItems = [
                URLQueryItem(name: "method", value: "listall"),
                URLQueryItem(name: "path", value: dir),
                URLQueryItem(name: "recursion", value: "1"),
                URLQueryItem(name: "start", value: "\(cursor)"),
                URLQueryItem(name: "limit", value: "\(limit)"),
                URLQueryItem(name: "web", value: "1"),
                URLQueryItem(name: "access_token", value: token)
            ]

            let data = try await performAuthorizedGET(url: components.url!)
            let decoded = try JSONDecoder().decode(BaiduListAllResponse.self, from: data)
            if decoded.errno != 0 {
                throw mapBaiduError(errno: decoded.errno, errmsg: decoded.errmsg)
            }

            let batch = decoded.list ?? []
            for entry in batch where entry.isdir == 0 {
                collected.append(RemoteEntry(
                    sourceID: source.id,
                    name: entry.serverFilename,
                    path: entry.path,
                    isDirectory: false,
                    size: entry.size,
                    modifiedAt: Date(timeIntervalSince1970: TimeInterval(entry.serverMtime)),
                    fsId: entry.fsId,
                    mimeType: nil
                ))
            }

            let hasMore = (decoded.hasMore ?? 0) == 1
            let nextCursor = decoded.cursor ?? (cursor + batch.count)
            if !hasMore || batch.isEmpty || nextCursor <= cursor {
                break
            }
            cursor = nextCursor
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        return collected
    }

    // MARK: - Streaming Range Endpoint Resolution

    func resolveStreamEndpoint(
        fsId: Int64?,
        path: String,
        knownSize: Int64? = nil,
        forceRefresh: Bool = false
    ) async throws -> ResolvedRangeEndpoint {
        let resolvedFsId: Int64
        if let fsId {
            resolvedFsId = fsId
        } else {
            resolvedFsId = try await lookupFsId(for: path)
        }

        if forceRefresh {
            await BaiduDlinkCache.shared.invalidate(sourceID: source.id, fsId: resolvedFsId)
        }

        let token = try await ensureValidAccessToken()
        let rawDlink: String
        if let cached = await BaiduDlinkCache.shared.get(sourceID: source.id, fsId: resolvedFsId) {
            rawDlink = cached
        } else {
            let metas = try await fetchFileMetas(fsIds: [resolvedFsId])
            guard let meta = metas.first, let dlink = meta.dlink, !dlink.isEmpty else {
                throw ProviderError.fileNotFound("未能获取百度网盘直链 (dlink)")
            }
            await BaiduDlinkCache.shared.set(sourceID: source.id, fsId: resolvedFsId, dlink: dlink)
            rawDlink = dlink
        }

        let latestToken = (try? await ensureValidAccessToken()) ?? token
        let separator = rawDlink.contains("?") ? "&" : "?"
        guard let streamURL = URL(string: "\(rawDlink)\(separator)access_token=\(latestToken)") else {
            throw ProviderError.invalidURL(rawDlink)
        }

        return ResolvedRangeEndpoint(
            url: streamURL,
            headers: [
                "User-Agent": Self.streamUserAgent
            ],
            knownTotalLength: knownSize
        )
    }

    func makeRangeByteSource(fsId: Int64?, path: String, knownSize: Int64) -> HTTPRangeByteSource {
        let client = self
        return HTTPRangeByteSource(knownLength: knownSize > 0 ? knownSize : nil) { forceRefresh in
            try await client.resolveStreamEndpoint(
                fsId: fsId,
                path: path,
                knownSize: knownSize > 0 ? knownSize : nil,
                forceRefresh: forceRefresh
            )
        }
    }

    func fetchImageBytes(fsId: Int64?, path: String, size: Int64) async throws -> Data {
        let endpoint = try await resolveStreamEndpoint(fsId: fsId, path: path, knownSize: size, forceRefresh: false)
        var request = URLRequest(url: endpoint.url)
        request.timeoutInterval = 45
        for (k, v) in endpoint.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let (data, http) = try await RangeHTTPClient.shared.performRequest(request, maxResponseBytes: 40 * 1024 * 1024)
        if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 410 {
            let refreshed = try await resolveStreamEndpoint(fsId: fsId, path: path, knownSize: size, forceRefresh: true)
            var retryReq = URLRequest(url: refreshed.url)
            retryReq.timeoutInterval = 45
            for (k, v) in refreshed.headers {
                retryReq.setValue(v, forHTTPHeaderField: k)
            }
            let (retryData, retryResp) = try await RangeHTTPClient.shared.performRequest(retryReq, maxResponseBytes: 40 * 1024 * 1024)
            guard (200...299).contains(retryResp.statusCode) else {
                throw ProviderError.httpError(retryResp.statusCode, "读取网盘图片失败")
            }
            return retryData
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError.httpError(http.statusCode, "读取网盘图片失败")
        }
        return data
    }

    /// Pre-warms dlink cache for a batch of fsIds (up to 100 per Baidu API call).
    func prefetchDlinks(fsIds: [Int64]) async {
        let unique = Array(Set(fsIds))
        guard !unique.isEmpty else { return }
        for start in stride(from: 0, to: unique.count, by: 80) {
            let slice = Array(unique[start..<min(start + 80, unique.count)])
            if let metas = (try? await fetchFileMetas(fsIds: slice)) {
                for meta in metas {
                    if let dlink = meta.dlink, !dlink.isEmpty {
                        await BaiduDlinkCache.shared.set(sourceID: source.id, fsId: meta.fsId, dlink: dlink)
                    }
                }
            }
        }
    }

    // MARK: - Internal API Calls

    private func lookupFsId(for path: String) async throws -> Int64 {
        let normalized = normalizePath(path)
        let parent = (normalized as NSString).deletingLastPathComponent
        let siblings = try await listDirectory(at: parent.isEmpty ? "/" : parent)
        if let matched = siblings.first(where: { $0.path == normalized }), let fsId = matched.fsId {
            return fsId
        }
        throw ProviderError.fileNotFound(path)
    }

    private func fetchFileMetas(fsIds: [Int64]) async throws -> [BaiduFileMeta] {
        let token = try await ensureValidAccessToken()
        let fsIdsParam = "[\(fsIds.map(String.init).joined(separator: ","))]"
        var components = URLComponents(string: "https://pan.baidu.com/rest/2.0/xpan/multimedia")!
        components.queryItems = [
            URLQueryItem(name: "method", value: "filemetas"),
            URLQueryItem(name: "fsids", value: fsIdsParam),
            URLQueryItem(name: "dlink", value: "1"),
            URLQueryItem(name: "access_token", value: token)
        ]

        let data = try await performAuthorizedGET(url: components.url!)
        let decoded = try JSONDecoder().decode(BaiduFileMetasResponse.self, from: data)
        if decoded.errno != 0 {
            throw mapBaiduError(errno: decoded.errno, errmsg: decoded.errmsg)
        }
        return decoded.list ?? []
    }

    private func performAuthorizedGET(
        url: URL,
        allowRefreshRetry: Bool = true,
        rateLimitAttempt: Int = 0
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue(Self.streamUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.parsingFailed("无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError.httpError(http.statusCode, "百度网盘接口 HTTP 异常")
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errno = json["errno"] as? Int {
            // Backoff on Baidu QPS rate limit
            if (errno == 31034 || errno == 31066) && rateLimitAttempt < 3 {
                try Task.checkCancellation()
                let delaySec = UInt64(1 << rateLimitAttempt)
                try await Task.sleep(nanoseconds: delaySec * 1_000_000_000)
                return try await performAuthorizedGET(
                    url: url,
                    allowRefreshRetry: allowRefreshRetry,
                    rateLimitAttempt: rateLimitAttempt + 1
                )
            }

            // Auto-refresh expired token
            if allowRefreshRetry && (errno == 111 || errno == -6) {
                if let newToken = (try? await refreshAccessToken()) {
                    if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                        comps.queryItems = (comps.queryItems ?? []).map { item in
                            item.name == "access_token"
                                ? URLQueryItem(name: "access_token", value: newToken)
                                : item
                        }
                        if let retriedURL = comps.url {
                            return try await performAuthorizedGET(url: retriedURL, allowRefreshRetry: false)
                        }
                    }
                }
            }
        }

        return data
    }

    func refreshAccessToken() async throws -> String {
        let refreshToken = KeychainHelper.baiduRefreshToken(for: source.id)
        let sourceSecret = KeychainHelper.baiduAppSecret(for: source.id)
        let appSecret = sourceSecret.isEmpty ? KeychainHelper.globalBaiduAppSecret() : sourceSecret
        guard !refreshToken.isEmpty, !source.baiduAppKey.isEmpty, !appSecret.isEmpty else {
            throw ProviderError.unauthorized("缺少 Refresh Token 或 AppKey/SecretKey，请重新授权")
        }

        var components = URLComponents(string: "https://openapi.baidu.com/oauth/2.0/token")!
        components.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: source.baiduAppKey),
            URLQueryItem(name: "client_secret", value: appSecret)
        ]

        let (data, _) = try await session.data(from: components.url!)
        let tokenResp = try JSONDecoder().decode(BaiduOAuthTokenResponse.self, from: data)
        guard let newAccess = tokenResp.accessToken, !newAccess.isEmpty else {
            throw ProviderError.unauthorized(tokenResp.errorDescription ?? "刷新令牌失败")
        }

        KeychainHelper.saveBaiduCredentials(
            accessToken: newAccess,
            refreshToken: tokenResp.refreshToken,
            appSecret: sourceSecret.isEmpty ? appSecret : nil,
            sourceID: source.id
        )
        return newAccess
    }

    private func ensureValidAccessToken() async throws -> String {
        let token = currentAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            return token
        }
        let refreshToken = KeychainHelper.baiduRefreshToken(for: source.id)
        let sourceSecret = KeychainHelper.baiduAppSecret(for: source.id)
        let appSecret = sourceSecret.isEmpty ? KeychainHelper.globalBaiduAppSecret() : sourceSecret
        if !refreshToken.isEmpty && !source.baiduAppKey.isEmpty && !appSecret.isEmpty {
            return try await refreshAccessToken()
        }
        throw ProviderError.unauthorized("尚未填入或获取百度网盘 Access Token")
    }

    private func mapBaiduError(errno: Int, errmsg: String?) -> ProviderError {
        switch errno {
        case -6, 111:
            return .unauthorized("百度网盘 Access Token 无效或已过期 (errno=\(errno))")
        case -9:
            return .fileNotFound("目录或文件不存在 (errno=-9)")
        case 31034:
            return .apiError(errno, "请求过于频繁，请稍后再试")
        default:
            return .apiError(errno, errmsg ?? "百度网盘接口错误")
        }
    }
}

// MARK: - Baidu OAuth 2.0 Manager

@MainActor
final class BaiduOAuthManager: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = BaiduOAuthManager()
    private var currentSession: ASWebAuthenticationSession?

    func authorize(
        appKey: String,
        appSecret: String,
        redirectURI: String
    ) async throws -> BaiduOAuthTokenResponse {
        var authComponents = URLComponents(string: "https://openapi.baidu.com/oauth/2.0/authorize")!
        authComponents.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: appKey),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: "basic,netdisk"),
            URLQueryItem(name: "display", value: "mobile")
        ]

        guard let authURL = authComponents.url,
              let callbackScheme = URL(string: redirectURI)?.scheme else {
            throw ProviderError.invalidURL("无效的 OAuth 回调地址：\(redirectURI)")
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: callbackScheme
            ) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: ProviderError.unauthorized("用户取消了授权"))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.currentSession = session
            session.start()
        }

        guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let code = comps.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw ProviderError.unauthorized("回调中未找到授权码 code")
        }

        var tokenComponents = URLComponents(string: "https://openapi.baidu.com/oauth/2.0/token")!
        tokenComponents.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_id", value: appKey),
            URLQueryItem(name: "client_secret", value: appSecret),
            URLQueryItem(name: "redirect_uri", value: redirectURI)
        ]

        let (data, _) = try await URLSession.shared.data(from: tokenComponents.url!)
        let tokenResponse = try JSONDecoder().decode(BaiduOAuthTokenResponse.self, from: data)
        guard let access = tokenResponse.accessToken, !access.isEmpty else {
            throw ProviderError.unauthorized(tokenResponse.errorDescription ?? "换取 Access Token 失败")
        }
        return tokenResponse
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

// MARK: - DTOs

struct BaiduUserInfo {
    let baiduName: String
    let vipType: Int
}

private struct BaiduUserInfoResponse: Decodable {
    let errno: Int?
    let errmsg: String?
    let baiduName: String?
    let netdiskName: String?
    let vipType: Int?

    enum CodingKeys: String, CodingKey {
        case errno, errmsg
        case baiduName = "baidu_name"
        case netdiskName = "netdisk_name"
        case vipType = "vip_type"
    }
}

private struct BaiduFileListResponse: Decodable {
    let errno: Int
    let errmsg: String?
    let list: [BaiduFileEntry]?
}

private struct BaiduListAllResponse: Decodable {
    let errno: Int
    let errmsg: String?
    let hasMore: Int?
    let cursor: Int?
    let list: [BaiduFileEntry]?

    enum CodingKeys: String, CodingKey {
        case errno, errmsg, cursor, list
        case hasMore = "has_more"
    }
}

private struct BaiduFileEntry: Decodable {
    let fsId: Int64
    let path: String
    let serverFilename: String
    let size: Int64
    let isdir: Int
    let serverMtime: Int64

    enum CodingKeys: String, CodingKey {
        case fsId = "fs_id"
        case path
        case serverFilename = "server_filename"
        case size, isdir
        case serverMtime = "server_mtime"
    }
}

private struct BaiduFileMetasResponse: Decodable {
    let errno: Int
    let errmsg: String?
    let list: [BaiduFileMeta]?
}

private struct BaiduFileMeta: Decodable {
    let fsId: Int64
    let filename: String?
    let dlink: String?

    enum CodingKeys: String, CodingKey {
        case fsId = "fs_id"
        case filename
        case dlink
    }
}

struct BaiduOAuthTokenResponse: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Int?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case errorDescription = "error_description"
    }
}
