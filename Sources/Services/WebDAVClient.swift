import Foundation

final class WebDAVClient: MangaSourceProvider, @unchecked Sendable {
    let source: MangaSource
    private let password: String

    init(source: MangaSource, password: String) {
        self.source = source
        self.password = password
    }

    private var authHeaders: [String: String] {
        var headers: [String: String] = [
            "User-Agent": "ManulReader-iOS/1.0"
        ]
        if !source.username.isEmpty || !password.isEmpty {
            let raw = "\(source.username):\(password)"
            if let data = raw.data(using: .utf8) {
                headers["Authorization"] = "Basic \(data.base64EncodedString())"
            }
        }
        return headers
    }

    private var credential: HTTPAuthCredential? {
        if source.username.isEmpty && password.isEmpty { return nil }
        return HTTPAuthCredential(username: source.username, password: password)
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
        let items = try await listDirectory(at: source.rootPath.isEmpty ? "/" : source.rootPath)
        return "连接成功，当前目录发现 \(items.count) 个项目"
    }

    func listDirectory(at path: String) async throws -> [RemoteEntry] {
        let normalizedTarget = normalizePath(path)
        let url = try buildURL(for: normalizedTarget, isDirectory: true)

        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.timeoutInterval = 45
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (key, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let propfindBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:resourcetype/>
            <d:getcontentlength/>
            <d:getlastmodified/>
            <d:getcontenttype/>
            <d:displayname/>
          </d:prop>
        </d:propfind>
        """
        request.httpBody = propfindBody.data(using: .utf8)

        let (data, http) = try await RangeHTTPClient.shared.performRequest(
            request,
            credential: credential,
            maxResponseBytes: 24 * 1024 * 1024
        )

        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderError.unauthorized("WebDAV 账号或密码错误 (HTTP \(http.statusCode))")
        }
        guard (200...299).contains(http.statusCode) || http.statusCode == 207 else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw ProviderError.httpError(http.statusCode, preview)
        }

        let basePathPrefix = extractBasePathPrefix()
        let parser = WebDAVXMLParser(
            sourceID: source.id,
            requestedPath: normalizedTarget,
            basePathPrefix: basePathPrefix
        )
        let parsed = try parser.parse(data: data)

        return parsed.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func makeRangeByteSource(path: String, knownSize: Int64) throws -> HTTPRangeByteSource {
        let normalized = normalizePath(path)
        let fileURL = try buildURL(for: normalized, isDirectory: false)
        let headers = authHeaders
        let cred = credential
        return HTTPRangeByteSource(knownLength: knownSize > 0 ? knownSize : nil) { _ in
            ResolvedRangeEndpoint(
                url: fileURL,
                headers: headers,
                knownTotalLength: knownSize > 0 ? knownSize : nil,
                credential: cred
            )
        }
    }

    func fetchImageBytes(path: String) async throws -> Data {
        let normalized = normalizePath(path)
        let fileURL = try buildURL(for: normalized, isDirectory: false)
        var req = URLRequest(url: fileURL)
        req.timeoutInterval = 45
        for (k, v) in authHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, http) = try await RangeHTTPClient.shared.performRequest(
            req,
            credential: credential,
            maxResponseBytes: 40 * 1024 * 1024
        )
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError.httpError(http.statusCode, "读取 WebDAV 图片失败")
        }
        return data
    }

    func buildURL(for path: String, isDirectory: Bool) throws -> URL {
        let baseStr = source.normalizedBaseURL
        guard !baseStr.isEmpty, var components = URLComponents(string: baseStr) else {
            throw ProviderError.invalidURL(source.baseURL)
        }

        let basePath = components.path == "/" ? "" : components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relativeSegments = path.split(separator: "/").map(String.init)

        var allSegments: [String] = []
        if !basePath.isEmpty {
            allSegments.append(contentsOf: basePath.split(separator: "/").map(String.init))
        }
        allSegments.append(contentsOf: relativeSegments)

        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        let encodedSegments = allSegments.map { segment in
            segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
        }

        var joinedPath = "/" + encodedSegments.joined(separator: "/")
        if isDirectory && !joinedPath.hasSuffix("/") {
            joinedPath += "/"
        }

        components.percentEncodedPath = joinedPath
        guard let finalURL = components.url else {
            throw ProviderError.invalidURL("\(baseStr)\(path)")
        }
        return finalURL
    }

    private func extractBasePathPrefix() -> String {
        guard let base = URL(string: source.normalizedBaseURL) else { return "" }
        let path = base.path
        if path == "/" { return "" }
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

// MARK: - RFC 4918 XML Parser

private final class WebDAVXMLParser: NSObject, XMLParserDelegate {
    private let sourceID: UUID
    private let requestedPath: String
    private let basePathPrefix: String

    private var results: [RemoteEntry] = []
    private var currentHref = ""
    private var currentDisplayName = ""
    private var currentContentLength: Int64 = 0
    private var currentLastModified: Date?
    private var currentContentType: String?
    private var currentIsCollection = false

    private var insideResponse = false
    private var insideResourceType = false
    private var textBuffer = ""

    private static let httpDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return df
    }()

    private static let isoDateFormatter = ISO8601DateFormatter()

    init(sourceID: UUID, requestedPath: String, basePathPrefix: String) {
        self.sourceID = sourceID
        self.requestedPath = requestedPath
        self.basePathPrefix = basePathPrefix
    }

    func parse(data: Data) throws -> [RemoteEntry] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "XML 解析异常"
            throw ProviderError.parsingFailed(reason)
        }
        return results
    }

    private func localTagName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = localTagName(elementName)
        textBuffer = ""
        if tag == "response" {
            insideResponse = true
            currentHref = ""
            currentDisplayName = ""
            currentContentLength = 0
            currentLastModified = nil
            currentContentType = nil
            currentIsCollection = false
        } else if insideResponse && tag == "resourcetype" {
            insideResourceType = true
        } else if insideResourceType && tag == "collection" {
            currentIsCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = localTagName(elementName)
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if insideResponse {
            switch tag {
            case "href": currentHref = trimmed
            case "displayname": currentDisplayName = trimmed
            case "getcontentlength": currentContentLength = Int64(trimmed) ?? 0
            case "getlastmodified":
                currentLastModified = Self.httpDateFormatter.date(from: trimmed)
                    ?? Self.isoDateFormatter.date(from: trimmed)
            case "getcontenttype": currentContentType = trimmed.isEmpty ? nil : trimmed
            case "resourcetype": insideResourceType = false
            case "response":
                finalizeCurrentItem()
                insideResponse = false
            default: break
            }
        }
        textBuffer = ""
    }

    private func finalizeCurrentItem() {
        guard !currentHref.isEmpty else { return }

        var rawPath: String
        if let parsedURL = URL(string: currentHref), parsedURL.scheme != nil {
            rawPath = parsedURL.path
        } else {
            rawPath = currentHref.removingPercentEncoding ?? currentHref
        }
        if rawPath.contains("%"), let decoded = rawPath.removingPercentEncoding {
            rawPath = decoded
        }

        if !basePathPrefix.isEmpty {
            let decodedPrefix = basePathPrefix.removingPercentEncoding ?? basePathPrefix
            if rawPath.hasPrefix(decodedPrefix) {
                rawPath = String(rawPath.dropFirst(decodedPrefix.count))
            }
        }

        let isTrailingSlash = rawPath.hasSuffix("/")
        var normalized = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.hasPrefix("/") { normalized = "/" + normalized }
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }

        let cleanRequested = requestedPath.count > 1 && requestedPath.hasSuffix("/")
            ? String(requestedPath.dropLast())
            : requestedPath
        if normalized == cleanRequested { return }

        let isDir = currentIsCollection || isTrailingSlash
        let fallbackName = (normalized as NSString).lastPathComponent
        let name = currentDisplayName.isEmpty ? fallbackName : currentDisplayName
        guard !name.isEmpty, name != "." else { return }

        results.append(RemoteEntry(
            sourceID: sourceID,
            name: name,
            path: normalized,
            isDirectory: isDir,
            size: isDir ? 0 : currentContentLength,
            modifiedAt: currentLastModified,
            fsId: nil,
            mimeType: currentContentType
        ))
    }
}
