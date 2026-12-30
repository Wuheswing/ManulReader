import Foundation

struct HTTPAuthCredential: Sendable {
    let username: String
    let password: String
}

/// Resolved endpoint information returned dynamically so expiring CDN URLs (e.g., Baidu dlink)
/// can be seamlessly refreshed mid-reading session.
struct ResolvedRangeEndpoint: Sendable {
    let url: URL
    let headers: [String: String]
    let knownTotalLength: Int64?
    let credential: HTTPAuthCredential?

    init(
        url: URL,
        headers: [String: String] = [:],
        knownTotalLength: Int64? = nil,
        credential: HTTPAuthCredential? = nil
    ) {
        self.url = url
        self.headers = headers
        self.knownTotalLength = knownTotalLength
        self.credential = credential
    }
}

/// Dedicated HTTP client that:
/// 1. Preserves `Range`, `User-Agent`, and `Authorization` across 301/302/307/308 redirects (critical for Baidu PCS CDN).
/// 2. Supports both HTTP Basic and HTTP Digest auth challenges (critical for Calibre OPDS & WebDAV).
/// 3. Aborts early if a non-Range server attempts to return >40MB on a `200 OK` range probe.
final class RangeHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = RangeHTTPClient()

    private static let maxFallback200Bytes: Int64 = 40 * 1024 * 1024

    private final class TaskState {
        let credential: HTTPAuthCredential?
        let isRangeRequest: Bool
        let rangeStart: Int64
        let rangeEnd: Int64
        let maxBufferedBytes: Int64
        var response: HTTPURLResponse?
        var data = Data()
        var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        var didResume = false
        var authAttemptCount = 0
        let preservedHeaders: [String: String]

        init(
            credential: HTTPAuthCredential?,
            isRangeRequest: Bool,
            rangeStart: Int64,
            rangeEnd: Int64,
            maxBufferedBytes: Int64,
            preservedHeaders: [String: String]
        ) {
            self.credential = credential
            self.isRangeRequest = isRangeRequest
            self.rangeStart = rangeStart
            self.rangeEnd = rangeEnd
            self.maxBufferedBytes = maxBufferedBytes
            self.preservedHeaders = preservedHeaders
        }
    }

    private let lock = NSLock()
    private var states: [Int: TaskState] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 120
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func performRequest(
        _ request: URLRequest,
        credential: HTTPAuthCredential? = nil,
        maxResponseBytes: Int64 = 60 * 1024 * 1024
    ) async throws -> (Data, HTTPURLResponse) {
        var preserved: [String: String] = [:]
        for key in ["User-Agent", "Range", "Authorization", "Referer"] {
            if let value = request.value(forHTTPHeaderField: key) {
                preserved[key] = value
            }
        }
        return try await execute(
            request: request,
            credential: credential,
            isRangeRequest: false,
            rangeStart: 0,
            rangeEnd: 0,
            maxBufferedBytes: maxResponseBytes,
            preservedHeaders: preserved
        )
    }

    func probeTotalLength(endpoint: ResolvedRangeEndpoint) async throws -> Int64 {
        if let known = endpoint.knownTotalLength, known > 0 {
            return known
        }

        // Try HEAD first (fast on WebDAV / OPDS / standard CDNs)
        var headReq = URLRequest(url: endpoint.url)
        headReq.httpMethod = "HEAD"
        headReq.timeoutInterval = 30
        for (k, v) in endpoint.headers {
            headReq.setValue(v, forHTTPHeaderField: k)
        }

        if let (_, headResp) = try? await performRequest(headReq, credential: endpoint.credential, maxResponseBytes: 1024 * 1024),
           (200...299).contains(headResp.statusCode) {
            if headResp.expectedContentLength > 0 {
                return headResp.expectedContentLength
            }
            if let lenStr = headResp.value(forHTTPHeaderField: "Content-Length"),
               let len = Int64(lenStr), len > 0 {
                return len
            }
        }

        // Fallback: 1-byte Range probe (`bytes=0-0`) to parse `Content-Range: bytes 0-0/TOTAL`
        var probeReq = URLRequest(url: endpoint.url)
        probeReq.httpMethod = "GET"
        probeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (k, v) in endpoint.headers {
            probeReq.setValue(v, forHTTPHeaderField: k)
        }
        var preserved = endpoint.headers
        preserved["Range"] = "bytes=0-0"

        let (data, resp) = try await execute(
            request: probeReq,
            credential: endpoint.credential,
            isRangeRequest: true,
            rangeStart: 0,
            rangeEnd: 0,
            maxBufferedBytes: Self.maxFallback200Bytes,
            preservedHeaders: preserved
        )

        if resp.statusCode == 206,
           let contentRange = resp.value(forHTTPHeaderField: "Content-Range"),
           let total = Self.parseTotalLength(from: contentRange) {
            return total
        }
        if resp.statusCode == 200 {
            if resp.expectedContentLength > 0 {
                return resp.expectedContentLength
            }
            return Int64(data.count)
        }
        throw ProviderError.httpError(resp.statusCode, "无法获取文件长度")
    }

    func fetchRange(
        endpoint: ResolvedRangeEndpoint,
        offset: Int64,
        length: Int
    ) async throws -> Data {
        guard length > 0 else { return Data() }
        let start = max(0, offset)
        let end = start + Int64(length) - 1
        let rangeValue = "bytes=\(start)-\(end)"

        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 45
        for (k, v) in endpoint.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.setValue(rangeValue, forHTTPHeaderField: "Range")

        var preserved = endpoint.headers
        preserved["Range"] = rangeValue

        let (data, resp) = try await execute(
            request: request,
            credential: endpoint.credential,
            isRangeRequest: true,
            rangeStart: start,
            rangeEnd: end,
            maxBufferedBytes: Self.maxFallback200Bytes,
            preservedHeaders: preserved
        )

        if resp.statusCode == 206 {
            return data
        }
        if resp.statusCode == 200 {
            let startIdx = Int(start)
            guard startIdx < data.count else {
                return Data()
            }
            let endIdx = min(data.count, Int(end) + 1)
            return Data(data[startIdx..<endIdx])
        }
        if resp.statusCode == 401 || resp.statusCode == 403 {
            throw ProviderError.unauthorized("HTTP \(resp.statusCode) 直链鉴权失效或无权访问")
        }
        if resp.statusCode == 410 {
            throw ProviderError.httpError(410, "直链已过期")
        }
        throw ProviderError.httpError(resp.statusCode, "分片读取失败")
    }

    private func execute(
        request: URLRequest,
        credential: HTTPAuthCredential?,
        isRangeRequest: Bool,
        rangeStart: Int64,
        rangeEnd: Int64,
        maxBufferedBytes: Int64,
        preservedHeaders: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        let task = session.dataTask(with: request)
        let taskID = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let state = TaskState(
                    credential: credential,
                    isRangeRequest: isRangeRequest,
                    rangeStart: rangeStart,
                    rangeEnd: rangeEnd,
                    maxBufferedBytes: maxBufferedBytes,
                    preservedHeaders: preservedHeaders
                )
                state.continuation = continuation
                lock.lock()
                states[taskID] = state
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func parseTotalLength(from contentRange: String) -> Int64? {
        guard let slashIdx = contentRange.lastIndex(of: "/") else { return nil }
        let suffix = contentRange[contentRange.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
        if suffix == "*" { return nil }
        return Int64(suffix)
    }

    private func removeState(for taskID: Int) -> TaskState? {
        lock.lock()
        defer { lock.unlock() }
        return states.removeValue(forKey: taskID)
    }

    private func getState(for taskID: Int) -> TaskState? {
        lock.lock()
        defer { lock.unlock() }
        return states[taskID]
    }

    // MARK: - URLSessionTaskDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var modified = request
        if let state = getState(for: task.taskIdentifier) {
            for (header, value) in state.preservedHeaders {
                if header.caseInsensitiveCompare("Authorization") == .orderedSame {
                    // Only keep Authorization on same host redirects
                    if let origHost = task.originalRequest?.url?.host,
                       let newHost = request.url?.host,
                       origHost.caseInsensitiveCompare(newHost) == .orderedSame {
                        modified.setValue(value, forHTTPHeaderField: header)
                    }
                    continue
                }
                if modified.value(forHTTPHeaderField: header) == nil || header.caseInsensitiveCompare("User-Agent") == .orderedSame {
                    modified.setValue(value, forHTTPHeaderField: header)
                }
            }
        } else if let original = task.originalRequest {
            if let range = original.value(forHTTPHeaderField: "Range") {
                modified.setValue(range, forHTTPHeaderField: "Range")
            }
            if let ua = original.value(forHTTPHeaderField: "User-Agent") {
                modified.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
        }
        completionHandler(modified)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest {
            if let state = getState(for: task.taskIdentifier),
               let cred = state.credential,
               state.authAttemptCount < 2 {
                state.authAttemptCount += 1
                let urlCredential = URLCredential(
                    user: cred.username,
                    password: cred.password,
                    persistence: .forSession
                )
                completionHandler(.useCredential, urlCredential)
                return
            }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let state = getState(for: dataTask.taskIdentifier) else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        state.response = http

        if state.isRangeRequest && http.statusCode == 200 {
            if http.expectedContentLength > state.maxBufferedBytes {
                state.didResume = true
                let cont = state.continuation
                state.continuation = nil
                removeState(for: dataTask.taskIdentifier)
                completionHandler(.cancel)
                cont?.resume(throwing: ProviderError.rangeNotSupported(
                    "目标服务器忽略了 Range 请求并返回了整包（超过 40MB），为防止内存溢出已中止。"
                ))
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let state = getState(for: dataTask.taskIdentifier) else { return }
        if Int64(state.data.count + data.count) > state.maxBufferedBytes {
            state.didResume = true
            let cont = state.continuation
            state.continuation = nil
            removeState(for: dataTask.taskIdentifier)
            dataTask.cancel()
            cont?.resume(throwing: ProviderError.rangeNotSupported("响应体积超出安全缓冲上限。"))
            return
        }
        state.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let state = removeState(for: task.taskIdentifier), !state.didResume else {
            return
        }
        state.didResume = true
        let cont = state.continuation
        state.continuation = nil

        if let error {
            cont?.resume(throwing: error)
            return
        }
        guard let http = state.response else {
            cont?.resume(throwing: ProviderError.parsingFailed("无效的 HTTP 响应"))
            return
        }
        cont?.resume(returning: (state.data, http))
    }
}
