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
/// 1. Serializes delegate callbacks and guards continuation resumption atomically (prevents double-resume crashes).
/// 2. Preserves `Range`, `User-Agent`, and `Authorization` across 301/302/307/308 redirects (critical for Baidu PCS CDN).
/// 3. Supports both HTTP Basic and HTTP Digest auth challenges (critical for Calibre OPDS & WebDAV).
/// 4. Streams large archives directly to disk (`downloadToFile`) with live byte progress and minimal RAM usage.
final class RangeHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = RangeHTTPClient()

    private static let maxFallback200Bytes: Int64 = 80 * 1024 * 1024

    private final class TaskState {
        let credential: HTTPAuthCredential?
        let isRangeRequest: Bool
        let rangeStart: Int64
        let rangeEnd: Int64
        let maxBufferedBytes: Int64
        var response: HTTPURLResponse?
        var data = Data()
        var destinationFileHandle: FileHandle?
        var bytesWritten: Int64 = 0
        var expectedBytes: Int64 = 0
        var lastProgressEmitAt: TimeInterval = 0
        var onProgress: (@Sendable (Int64, Int64) async -> Void)?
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
            preservedHeaders: [String: String],
            destinationFileHandle: FileHandle? = nil,
            expectedBytes: Int64 = 0,
            onProgress: (@Sendable (Int64, Int64) async -> Void)? = nil
        ) {
            self.credential = credential
            self.isRangeRequest = isRangeRequest
            self.rangeStart = rangeStart
            self.rangeEnd = rangeEnd
            self.maxBufferedBytes = maxBufferedBytes
            self.preservedHeaders = preservedHeaders
            self.destinationFileHandle = destinationFileHandle
            self.expectedBytes = expectedBytes
            self.onProgress = onProgress
        }
    }

    private let lock = NSLock()
    private var states: [Int: TaskState] = [:]
    private let delegateQueue: OperationQueue
    private var session: URLSession!

    override init() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        queue.name = "com.manul.rangehttp"
        self.delegateQueue = queue
        super.init()

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 180
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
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

        let isBaiduHost = endpoint.url.host?.lowercased().contains("baidu") == true

        // Skip HEAD on Baidu PCS nodes where HEAD is frequently rejected or omits Content-Length
        if !isBaiduHost {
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
        }

        // Primary probe on Baidu & fallback elsewhere: 1-byte Range GET (`bytes=0-0`)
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
        if resp.statusCode == 401 || resp.statusCode == 403 {
            throw ProviderError.unauthorized("HTTP \(resp.statusCode) 直链鉴权失效或无权访问")
        }
        throw ProviderError.httpError(resp.statusCode, "无法获取文件长度")
    }

    func fetchRange(
        endpoint: ResolvedRangeEndpoint,
        offset: Int64,
        length: Int
    ) async throws -> (bytes: Data, wholeFile: Data?) {
        guard offset >= 0, length > 0, offset <= Int64.max - Int64(length) else {
            throw ProviderError.parsingFailed("分片范围无效")
        }
        let start = offset
        let end = start + Int64(length) - 1
        let rangeValue = "bytes=\(start)-\(end)"

        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 45
        for (k, v) in endpoint.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(rangeValue, forHTTPHeaderField: "Range")

        var preserved = endpoint.headers
        preserved["Accept-Encoding"] = "identity"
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
            let header = resp.value(forHTTPHeaderField: "Content-Range")?.lowercased() ?? ""
            guard data.count == length, header.hasPrefix("bytes \(start)-\(end)/") else {
                throw ProviderError.parsingFailed("网盘返回的分片位置或长度不正确，请刷新目录后重试")
            }
            return (data, nil)
        }
        if resp.statusCode == 200 {
            if let known = endpoint.knownTotalLength, known > 0, known != Int64(data.count) {
                throw ProviderError.parsingFailed("网盘未返回预期文件，请检查授权或刷新目录")
            }
            guard let slice = data.safeSlice(offset: Int(start), length: length) else {
                throw ProviderError.parsingFailed("服务器返回的文件不完整")
            }
            return (slice, data)
        }
        if resp.statusCode == 401 || resp.statusCode == 403 {
            throw ProviderError.unauthorized("HTTP \(resp.statusCode) 直链鉴权失效或无权访问")
        }
        if resp.statusCode == 410 {
            throw ProviderError.httpError(410, "直链已过期")
        }
        throw ProviderError.httpError(resp.statusCode, "分片读取失败")
    }

    /// Streams a remote file directly to disk without buffering the whole archive into memory.
    func downloadToFile(
        endpoint: ResolvedRangeEndpoint,
        destinationURL: URL,
        onProgress: (@Sendable (Int64, Int64) async -> Void)? = nil
    ) async throws {
        let fm = FileManager.default
        let tempURL = destinationURL.appendingPathExtension("part")
        if fm.fileExists(atPath: tempURL.path) {
            try? fm.removeItem(at: tempURL)
        }
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw ProviderError.parsingFailed("无法创建临时缓存文件")
        }
        let handle = try FileHandle(forWritingTo: tempURL)

        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        for (k, v) in endpoint.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        var preserved = endpoint.headers
        for key in ["User-Agent", "Authorization", "Referer"] {
            if let value = request.value(forHTTPHeaderField: key) {
                preserved[key] = value
            }
        }

        do {
            let (_, http) = try await execute(
                request: request,
                credential: endpoint.credential,
                isRangeRequest: false,
                rangeStart: 0,
                rangeEnd: 0,
                maxBufferedBytes: 2 * 1024 * 1024 * 1024, // 2 GB safety cap for streamed files
                preservedHeaders: preserved,
                destinationFileHandle: handle,
                expectedBytes: endpoint.knownTotalLength ?? 0,
                onProgress: onProgress
            )
            try? handle.close()

            guard (200...299).contains(http.statusCode) else {
                try? fm.removeItem(at: tempURL)
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw ProviderError.unauthorized("HTTP \(http.statusCode) 下载鉴权失效或无权访问")
                }
                if http.statusCode == 410 {
                    throw ProviderError.httpError(410, "直链已过期")
                }
                throw ProviderError.httpError(http.statusCode, "下载归档失败")
            }

            if fm.fileExists(atPath: destinationURL.path) {
                try? fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: tempURL, to: destinationURL)
        } catch {
            try? handle.close()
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }

    private func execute(
        request: URLRequest,
        credential: HTTPAuthCredential?,
        isRangeRequest: Bool,
        rangeStart: Int64,
        rangeEnd: Int64,
        maxBufferedBytes: Int64,
        preservedHeaders: [String: String],
        destinationFileHandle: FileHandle? = nil,
        expectedBytes: Int64 = 0,
        onProgress: (@Sendable (Int64, Int64) async -> Void)? = nil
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
                    preservedHeaders: preservedHeaders,
                    destinationFileHandle: destinationFileHandle,
                    expectedBytes: expectedBytes,
                    onProgress: onProgress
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

    private func getState(for taskID: Int) -> TaskState? {
        lock.lock()
        defer { lock.unlock() }
        return states[taskID]
    }

    private func finishTask(_ taskID: Int, result: Result<(Data, HTTPURLResponse), Error>) {
        var continuationToResume: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        lock.lock()
        if let state = states.removeValue(forKey: taskID), !state.didResume {
            state.didResume = true
            continuationToResume = state.continuation
            state.continuation = nil
        }
        lock.unlock()
        continuationToResume?.resume(with: result)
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
                // Always preserve User-Agent & Range across Baidu 302 CDN redirects
                modified.setValue(value, forHTTPHeaderField: header)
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
            finishTask(dataTask.taskIdentifier, result: .failure(ProviderError.parsingFailed("无效的 HTTP 响应")))
            return
        }
        state.response = http
        if http.expectedContentLength > 0 {
            state.expectedBytes = http.expectedContentLength
        }

        if state.isRangeRequest && state.destinationFileHandle == nil && http.statusCode == 200 {
            if http.expectedContentLength > state.maxBufferedBytes {
                completionHandler(.cancel)
                finishTask(dataTask.taskIdentifier, result: .failure(ProviderError.rangeNotSupported(
                    "目标服务器忽略了 Range 请求并返回了整包（超过 80MB）。"
                )))
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let state = getState(for: dataTask.taskIdentifier) else { return }

        if let handle = state.destinationFileHandle {
            do {
                try handle.write(contentsOf: data)
                state.bytesWritten += Int64(data.count)
                if state.bytesWritten > state.maxBufferedBytes {
                    dataTask.cancel()
                    finishTask(dataTask.taskIdentifier, result: .failure(ProviderError.rangeNotSupported("下载体积超出安全上限。")))
                    return
                }
                let now = Date().timeIntervalSince1970
                if let onProgress = state.onProgress, (now - state.lastProgressEmitAt) >= 0.25 {
                    state.lastProgressEmitAt = now
                    let done = state.bytesWritten
                    let total = state.expectedBytes
                    Task { await onProgress(done, total) }
                }
            } catch {
                dataTask.cancel()
                finishTask(dataTask.taskIdentifier, result: .failure(error))
            }
            return
        }

        if Int64(state.data.count + data.count) > state.maxBufferedBytes {
            dataTask.cancel()
            finishTask(dataTask.taskIdentifier, result: .failure(ProviderError.rangeNotSupported("响应体积超出安全缓冲上限。")))
            return
        }
        state.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let state = getState(for: task.taskIdentifier) else { return }
        if let error {
            finishTask(task.taskIdentifier, result: .failure(error))
            return
        }
        guard let http = state.response else {
            finishTask(task.taskIdentifier, result: .failure(ProviderError.parsingFailed("无效的 HTTP 响应")))
            return
        }
        if let onProgress = state.onProgress, state.destinationFileHandle != nil {
            let done = state.bytesWritten
            let total = max(done, state.expectedBytes)
            Task { await onProgress(done, total) }
        }
        finishTask(task.taskIdentifier, result: .success((state.data, http)))
    }
}
