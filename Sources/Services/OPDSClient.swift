import Foundation

/// OPDS 1.2 Atom XML / Komga / Kavita / Calibre client.
/// Supports both HTTP Basic Auth and Calibre's HTTP Digest Auth via `RangeHTTPClient`.
final class OPDSClient: MangaSourceProvider, @unchecked Sendable {
    let source: MangaSource
    private let password: String

    init(source: MangaSource, password: String) {
        self.source = source
        self.password = password
    }

    var credential: HTTPAuthCredential? {
        if source.username.isEmpty && password.isEmpty { return nil }
        return HTTPAuthCredential(username: source.username, password: password)
    }

    private var defaultHeaders: [String: String] {
        [
            "User-Agent": "ManulReader-iOS/1.0",
            "Accept": "application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.8"
        ]
    }

    func testConnection() async throws -> String {
        let items = try await listDirectory(at: source.normalizedBaseURL)
        return "已连接 OPDS 书库，当前目录发现 \(items.count) 个条目"
    }

    func listDirectory(at path: String) async throws -> [RemoteEntry] {
        let targetURLString = (path.hasPrefix("http://") || path.hasPrefix("https://")) ? path : source.normalizedBaseURL
        guard let url = URL(string: targetURLString) else {
            throw ProviderError.invalidURL(targetURLString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 45
        for (k, v) in defaultHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let (data, http) = try await RangeHTTPClient.shared.performRequest(
            request,
            credential: credential,
            maxResponseBytes: 16 * 1024 * 1024
        )
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderError.unauthorized("OPDS 认证失败 (HTTP \(http.statusCode))，请检查用户名与密码")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError.httpError(http.statusCode, "获取 OPDS 目录失败")
        }

        let parser = OPDSAtomParser(sourceID: source.id, baseURL: url)
        return try parser.parse(data: data)
    }

    func makeRangeByteSource(downloadURLString: String, knownSize: Int64) throws -> HTTPRangeByteSource {
        guard let url = URL(string: downloadURLString) else {
            throw ProviderError.invalidURL(downloadURLString)
        }
        let cred = credential
        let headers = ["User-Agent": "ManulReader-iOS/1.0"]
        return HTTPRangeByteSource(knownLength: knownSize > 0 ? knownSize : nil) { _ in
            ResolvedRangeEndpoint(
                url: url,
                headers: headers,
                knownTotalLength: knownSize > 0 ? knownSize : nil,
                credential: cred
            )
        }
    }
}

// MARK: - OPDS Atom XML Parser

private final class OPDSAtomParser: NSObject, XMLParserDelegate {
    private let sourceID: UUID
    private let baseURL: URL

    private var entries: [RemoteEntry] = []
    private var insideEntry = false
    private var currentTitle = ""
    private var currentAcquisitionURL: String?
    private var currentAcquisitionMime: String?
    private var currentAcquisitionLength: Int64 = 0
    private var currentNavURL: String?
    private var textBuffer = ""

    init(sourceID: UUID, baseURL: URL) {
        self.sourceID = sourceID
        self.baseURL = baseURL
    }

    func parse(data: Data) throws -> [RemoteEntry] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "OPDS Atom XML 解析失败"
            throw ProviderError.parsingFailed(reason)
        }
        return entries
    }

    private func localName(_ name: String) -> String {
        if let idx = name.lastIndex(of: ":") {
            return String(name[name.index(after: idx)...]).lowercased()
        }
        return name.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = localName(elementName)
        textBuffer = ""

        if tag == "entry" {
            insideEntry = true
            currentTitle = ""
            currentAcquisitionURL = nil
            currentAcquisitionMime = nil
            currentAcquisitionLength = 0
            currentNavURL = nil
        } else if insideEntry && tag == "link" {
            let rel = (attributeDict["rel"] ?? "").lowercased()
            let href = attributeDict["href"] ?? ""
            let type = (attributeDict["type"] ?? "").lowercased()
            let length = Int64(attributeDict["length"] ?? "0") ?? 0
            guard !href.isEmpty else { return }

            let resolved = URL(string: href, relativeTo: baseURL)?.absoluteString ?? href

            if rel.contains("opds-spec.org/acquisition") || isComicMime(type) {
                // Prefer CBZ / ZIP over other formats when multiple links exist
                if currentAcquisitionURL == nil || type.contains("cbz") || type.contains("zip") {
                    currentAcquisitionURL = resolved
                    currentAcquisitionMime = type.isEmpty ? nil : type
                    currentAcquisitionLength = length
                }
            } else if type.contains("application/atom+xml") || rel == "subsection" {
                if currentNavURL == nil {
                    currentNavURL = resolved
                }
            }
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
        let tag = localName(elementName)
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        if insideEntry {
            if tag == "title" && currentTitle.isEmpty {
                currentTitle = trimmed
            } else if tag == "entry" {
                finalizeEntry()
                insideEntry = false
            }
        }
        textBuffer = ""
    }

    private func isComicMime(_ mime: String) -> Bool {
        mime.contains("comicbook") || mime.contains("application/zip") || mime.contains("application/epub+zip") || mime.contains("application/pdf") || mime.contains("application/x-rar")
    }

    private func finalizeEntry() {
        let title = currentTitle.isEmpty ? "未命名条目" : currentTitle
        if let acqURL = currentAcquisitionURL {
            let ext = inferExtension(mime: currentAcquisitionMime, urlString: acqURL)
            let displayName = title.lowercased().hasSuffix(".\(ext)") ? title : "\(title).\(ext)"
            entries.append(RemoteEntry(
                sourceID: sourceID,
                name: displayName,
                path: acqURL,
                isDirectory: false,
                size: currentAcquisitionLength,
                modifiedAt: nil,
                fsId: nil,
                mimeType: currentAcquisitionMime,
                downloadURL: acqURL,
                isOPDSFeed: false
            ))
        } else if let navURL = currentNavURL {
            entries.append(RemoteEntry(
                sourceID: sourceID,
                name: title,
                path: navURL,
                isDirectory: true,
                size: 0,
                modifiedAt: nil,
                fsId: nil,
                mimeType: "application/atom+xml",
                downloadURL: nil,
                isOPDSFeed: true
            ))
        }
    }

    private func inferExtension(mime: String?, urlString: String) -> String {
        let m = (mime ?? "").lowercased()
        if m.contains("cbz") || m.contains("comicbook+zip") { return "cbz" }
        if m.contains("cbr") || m.contains("comicbook-rar") { return "cbr" }
        if m.contains("pdf") { return "pdf" }
        if m.contains("epub") { return "epub" }
        if m.contains("zip") { return "zip" }
        let urlExt = URL(string: urlString)?.pathExtension.lowercased() ?? ""
        if RemoteEntry.supportedArchiveExtensions.contains(urlExt) { return urlExt }
        return "cbz"
    }
}
