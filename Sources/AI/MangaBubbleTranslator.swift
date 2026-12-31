import Foundation
import UIKit
import Vision
import SwiftUI

#if canImport(Translation)
import Translation
#endif

// MARK: - OCR Observation & Speech Bubble Candidate

struct OCRLineBox: Sendable {
    let text: String
    /// Top-left origin normalized bounding box [0, 1] x [0, 1]
    let rect: CGRect
}

struct BubbleTranslationCandidate: Sendable, Identifiable {
    let id: String
    let normalizedRect: CGRect
    let rawText: String
    let isVertical: Bool
    let isDarkBackground: Bool
    let backgroundRed: CGFloat
    let backgroundGreen: CGFloat
    let backgroundBlue: CGFloat
    let averageCharHeight: CGFloat
}

// MARK: - Manga Bubble OCR & Clustering + LLM Translator

enum MangaBubbleTranslator {
    /// Step 1: High-accuracy Vision OCR + pixel-ray bubble clustering + vertical CJK reading-order reconstruction.
    static func extractBubbles(
        from image: UIImage,
        language: MangaSourceLanguage
    ) async throws -> [BubbleTranslationCandidate] {
        let normalized = image.normalizedUpImage()
        return try await Task.detached(priority: .userInitiated) {
            try detectAndCluster(image: normalized, language: language)
        }.value
    }

    private static func detectAndCluster(
        image: UIImage,
        language: MangaSourceLanguage
    ) throws -> [BubbleTranslationCandidate] {
        guard let cgImage = image.cgImage else {
            return []
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = language.visionLanguages
        request.minimumTextHeight = 0.012

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        var lines: [OCRLineBox] = []
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Convert Vision bottom-left coords to top-left normalized coords
            let box = obs.boundingBox
            let norm = CGRect(
                x: max(0, box.minX),
                y: max(0, 1.0 - box.maxY),
                width: min(1.0, box.width),
                height: min(1.0, box.height)
            )

            // Filter tiny page numbers along extreme margins
            if (norm.maxY > 0.94 || norm.minY < 0.04) && trimmed.count <= 3 && trimmed.allSatisfy({ $0.isNumber || $0 == "-" || $0 == " " }) {
                continue
            }
            lines.append(OCRLineBox(text: trimmed, rect: norm))
        }

        guard !lines.isEmpty else { return [] }

        let gray = GrayscaleBuffer(cgImage: cgImage, maxDimension: 520)
        let rgbSampler = RGBPixelSampler(cgImage: cgImage, maxDimension: 260)

        // Union-Find speech bubble clustering with pixel-ray border verification
        var parent = Array(0..<lines.count)
        func find(_ x: Int) -> Int {
            var cur = x
            while parent[cur] != cur {
                parent[cur] = parent[parent[cur]]
                cur = parent[cur]
            }
            return cur
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        for i in 0..<lines.count {
            for j in (i + 1)..<lines.count {
                let a = lines[i].rect
                let b = lines[j].rect
                let minDim = min(min(a.width, a.height), min(b.width, b.height))
                let threshold = max(0.025, minDim * 1.45)

                let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
                let dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
                let gap = hypot(dx, dy)
                guard gap <= threshold else { continue }

                if let gray, !rayStaysInsideBubble(buffer: gray, from: CGPoint(x: a.midX, y: a.midY), to: CGPoint(x: b.midX, y: b.midY)) {
                    continue
                }
                union(i, j)
            }
        }

        var groups: [Int: [OCRLineBox]] = [:]
        for idx in 0..<lines.count {
            groups[find(idx), default: []].append(lines[idx])
        }

        var candidates: [BubbleTranslationCandidate] = []
        let sortedGroups = groups.values.sorted { lhs, rhs in
            let lRect = unionRect(lhs.map(\.rect))
            let rRect = unionRect(rhs.map(\.rect))
            if abs(lRect.minY - rRect.minY) > 0.08 {
                return lRect.minY < rRect.minY
            }
            return language == .japanese ? (lRect.maxX > rRect.maxX) : (lRect.minX < rRect.minX)
        }

        for (idx, group) in sortedGroups.enumerated() {
            let rawUnion = unionRect(group.map(\.rect))
            let avgChar = max(0.015, group.map { min($0.rect.width, $0.rect.height) }.reduce(0, +) / CGFloat(group.count))
            let pad = min(0.022, avgChar * 0.25)
            let paddedRect = CGRect(
                x: max(0, rawUnion.minX - pad),
                y: max(0, rawUnion.minY - pad),
                width: min(1.0 - max(0, rawUnion.minX - pad), rawUnion.width + pad * 2),
                height: min(1.0 - max(0, rawUnion.minY - pad), rawUnion.height + pad * 2)
            )

            let verticalLinesCount = group.filter { $0.rect.height > $0.rect.width * 1.15 }.count
            let isVertical = (language == .japanese) && (
                verticalLinesCount * 2 >= group.count || rawUnion.height > rawUnion.width * 1.08
            )

            let joinedText = reconstructText(group: group, isVertical: isVertical, language: language)
            guard !joinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let bg = rgbSampler?.sampleBubbleBackground(in: paddedRect) ?? (r: 0.98, g: 0.97, b: 0.95)
            let lum = 0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b

            candidates.append(BubbleTranslationCandidate(
                id: "b_\(idx)",
                normalizedRect: paddedRect,
                rawText: joinedText,
                isVertical: isVertical,
                isDarkBackground: lum < 0.42,
                backgroundRed: bg.r,
                backgroundGreen: bg.g,
                backgroundBlue: bg.b,
                averageCharHeight: avgChar
            ))
        }

        return candidates
    }

    private static func rayStaysInsideBubble(buffer: GrayscaleBuffer, from a: CGPoint, to b: CGPoint) -> Bool {
        var minLum = 255
        var maxLum = 0
        for step in 0...8 {
            let t = CGFloat(step) / 8.0
            let px = Int((a.x + (b.x - a.x) * t) * CGFloat(buffer.width))
            let py = Int((a.y + (b.y - a.y) * t) * CGFloat(buffer.height))
            let lum = Int(buffer.luminance(x: px, y: py))
            minLum = min(minLum, lum)
            maxLum = max(maxLum, lum)
        }
        // Reject crossing a sharp black bubble outline border
        if maxLum - minLum >= 120 && minLum < 95 {
            return false
        }
        return true
    }

    private static func reconstructText(
        group: [OCRLineBox],
        isVertical: Bool,
        language: MangaSourceLanguage
    ) -> String {
        if isVertical {
            // Group into right-to-left columns, then sort top-to-bottom within each column
            let sortedByX = group.sorted { $0.rect.midX > $1.rect.midX }
            var columns: [[OCRLineBox]] = []
            for item in sortedByX {
                if let colIdx = columns.firstIndex(where: { col in
                    guard let rep = col.first else { return false }
                    return abs(rep.rect.midX - item.rect.midX) < max(rep.rect.width, item.rect.width) * 0.65
                }) {
                    columns[colIdx].append(item)
                } else {
                    columns.append([item])
                }
            }
            return columns.map { col in
                col.sorted { $0.rect.midY < $1.rect.midY }.map(\.text).joined()
            }.joined()
        } else {
            let sorted = group.sorted { lhs, rhs in
                if abs(lhs.rect.midY - rhs.rect.midY) > min(lhs.rect.height, rhs.rect.height) * 0.55 {
                    return lhs.rect.midY < rhs.rect.midY
                }
                return lhs.rect.minX < rhs.rect.minX
            }
            let sep = (language == .english) ? " " : ""
            return sorted.map(\.text).joined(separator: sep)
        }
    }

    private static func unionRect(_ rects: [CGRect]) -> CGRect {
        guard let first = rects.first else { return .zero }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    // MARK: - OpenAI-Compatible LLM Manga Batch Translator

    static func translateViaCloudLLM(
        candidates: [BubbleTranslationCandidate],
        sourceLanguage: MangaSourceLanguage,
        targetLanguageCode: String,
        baseURL: String,
        model: String,
        apiKey: String
    ) async throws -> [BubbleOverlay] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ProviderError.unauthorized("尚未配置云端大模型 API Key，请前往「设置」填入，或切换为 iOS 18+ 本地离线翻译。")
        }

        var cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanBase.hasSuffix("/") { cleanBase.removeLast() }
        let endpointString = cleanBase.hasSuffix("/chat/completions") ? cleanBase : "\(cleanBase)/chat/completions"
        guard let url = URL(string: endpointString) else {
            throw ProviderError.invalidURL(endpointString)
        }

        let payloadArray: [[String: String]] = candidates.map { ["id": $0.id, "text": $0.rawText] }
        let inputJSON = String(data: try JSONSerialization.data(withJSONObject: payloadArray), encoding: .utf8) ?? "[]"

        let systemPrompt = """
        你是一名专业漫画汉化翻译。请将输入的\(sourceLanguage.displayName)对话气泡 JSON 数组逐条翻译为自然、口语化、符合漫画语境的简体中文（目标语言：\(targetLanguageCode)）。
        严格要求：仅返回 JSON 对象 {"items":[{"id":"...","translation":"..."}]}，不要输出 Markdown 代码块或任何解释。
        """

        let body: [String: Any] = [
            "model": model.isEmpty ? "deepseek-chat" : model,
            "temperature": 0.3,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": inputJSON]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.parsingFailed("LLM 响应无效")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw ProviderError.httpError(http.statusCode, "翻译 API 错误：\(msg)")
        }

        let chatResp = try JSONDecoder().decode(LLMChatResponse.self, from: data)
        let rawContent = chatResp.choices.first?.message.content ?? ""
        let translationMap = parseTranslationMap(from: rawContent)

        return candidates.map { c in
            let translated = translationMap[c.id] ?? c.rawText
            return BubbleOverlay(
                id: c.id,
                normalizedRect: c.normalizedRect,
                rawText: c.rawText,
                translatedText: translated,
                isVertical: c.isVertical,
                isDarkBackground: c.isDarkBackground,
                backgroundRed: c.backgroundRed,
                backgroundGreen: c.backgroundGreen,
                backgroundBlue: c.backgroundBlue,
                averageCharHeight: c.averageCharHeight
            )
        }
    }

    private static func parseTranslationMap(from content: String) -> [String: String] {
        var cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"),
           start <= end {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            return [:]
        }
        var map: [String: String] = [:]
        for item in items {
            if let id = item["id"] as? String, let tr = item["translation"] as? String {
                map[id] = tr
            }
        }
        return map
    }

    private struct LLMChatResponse: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            let message: Message
        }
        struct Message: Decodable {
            let content: String
        }
    }
}

// MARK: - Lightweight RGB Background Sampler

private struct RGBPixelSampler {
    let width: Int
    let height: Int
    let bytes: [UInt8] // RGBA

    init?(cgImage: CGImage, maxDimension: Int) {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }
        let scale = min(1.0, Double(maxDimension) / Double(max(srcW, srcH)))
        let w = max(16, Int(Double(srcW) * scale))
        let h = max(16, Int(Double(srcH) * scale))

        var buffer = [UInt8](repeating: 255, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        self.width = w
        self.height = h
        self.bytes = buffer
    }

    /// Samples border-interior pixels of a bubble box to estimate paper/bubble fill color (ignoring dark ink glyphs).
    func sampleBubbleBackground(in rect: CGRect) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let x0 = max(0, Int(rect.minX * CGFloat(width)))
        let x1 = min(width - 1, Int(rect.maxX * CGFloat(width)))
        let y0 = max(0, Int(rect.minY * CGFloat(height)))
        let y1 = min(height - 1, Int(rect.maxY * CGFloat(height)))

        var samples: [(r: Int, g: Int, b: Int, lum: Int)] = []
        let stepX = max(1, (x1 - x0) / 8)
        let stepY = max(1, (y1 - y0) / 8)

        for x in stride(from: x0, through: x1, by: stepX) {
            for y in [y0, y1] {
                let idx = (y * width + x) * 4
                let r = Int(bytes[idx]), g = Int(bytes[idx + 1]), b = Int(bytes[idx + 2])
                let lum = (299 * r + 587 * g + 114 * b) / 1000
                samples.append((r, g, b, lum))
            }
        }
        for y in stride(from: y0, through: y1, by: stepY) {
            for x in [x0, x1] {
                let idx = (y * width + x) * 4
                let r = Int(bytes[idx]), g = Int(bytes[idx + 1]), b = Int(bytes[idx + 2])
                let lum = (299 * r + 587 * g + 114 * b) / 1000
                samples.append((r, g, b, lum))
            }
        }
        guard !samples.isEmpty else {
            return (0.98, 0.97, 0.95)
        }
        samples.sort { $0.lum < $1.lum }
        // Use 75th percentile to pick clean bubble background rather than dark text strokes
        let picked = samples[min(samples.count - 1, (samples.count * 3) / 4)]
        return (CGFloat(picked.r) / 255.0, CGFloat(picked.g) / 255.0, CGFloat(picked.b) / 255.0)
    }
}

// MARK: - iOS 18+ Isolated On-Device Translation Framework Coordinator & Host View

@MainActor
final class SystemTranslationCoordinator: ObservableObject {
    @Published var requestToken: Int = 0
    fileprivate var pendingCandidates: [BubbleTranslationCandidate] = []
    fileprivate var pendingSourceLanguage: Locale.Language?
    fileprivate var pendingTargetLanguage: Locale.Language?
    fileprivate var pendingCompletion: ((Result<[BubbleOverlay], Error>) -> Void)?

    func translateBatch(
        candidates: [BubbleTranslationCandidate],
        sourceLanguageCode: String,
        targetLanguageCode: String
    ) async throws -> [BubbleOverlay] {
        guard #available(iOS 18.0, *) else {
            throw ProviderError.unsupportedArchive("当前系统版本低于 iOS 18，请在设置中配置云端大模型翻译接口，或升级至 iOS 18+ 使用纯本地离线翻译。")
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.pendingCandidates = candidates
            self.pendingSourceLanguage = Locale.Language(identifier: sourceLanguageCode)
            self.pendingTargetLanguage = Locale.Language(identifier: targetLanguageCode)
            self.pendingCompletion = { result in
                continuation.resume(with: result)
            }
            self.requestToken &+= 1
        }
    }

    fileprivate func consumePending() -> (
        candidates: [BubbleTranslationCandidate],
        source: Locale.Language?,
        target: Locale.Language?,
        completion: ((Result<[BubbleOverlay], Error>) -> Void)?
    ) {
        let out = (pendingCandidates, pendingSourceLanguage, pendingTargetLanguage, pendingCompletion)
        pendingCandidates = []
        pendingCompletion = nil
        return out
    }
}

#if canImport(Translation)
/// Isolated SwiftUI view keeping `TranslationSession.Configuration` strictly inside `@available(iOS 18.0, *)`
/// so deployment target stays safely compatible with iOS 17.0.
@available(iOS 18.0, *)
struct SystemTranslationHostView: View {
    @ObservedObject var coordinator: SystemTranslationCoordinator
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onAppear {
                triggerPendingIfNeeded()
            }
            .onChange(of: coordinator.requestToken) { _, _ in
                triggerPendingIfNeeded()
            }
            .translationTask(configuration) { session in
                let payload = await MainActor.run { coordinator.consumePending() }
                guard !payload.candidates.isEmpty, let completion = payload.completion else { return }

                let requests = payload.candidates.map {
                    TranslationSession.Request(sourceText: $0.rawText, clientIdentifier: $0.id)
                }

                do {
                    let responses = try await session.translations(from: requests)
                    var map: [String: String] = [:]
                    for resp in responses {
                        if let cid = resp.clientIdentifier {
                            map[cid] = resp.targetText
                        }
                    }
                    let overlays = payload.candidates.map { c in
                        BubbleOverlay(
                            id: c.id,
                            normalizedRect: c.normalizedRect,
                            rawText: c.rawText,
                            translatedText: map[c.id] ?? c.rawText,
                            isVertical: c.isVertical,
                            isDarkBackground: c.isDarkBackground,
                            backgroundRed: c.backgroundRed,
                            backgroundGreen: c.backgroundGreen,
                            backgroundBlue: c.backgroundBlue,
                            averageCharHeight: c.averageCharHeight
                        )
                    }
                    await MainActor.run {
                        completion(.success(overlays))
                    }
                } catch {
                    await MainActor.run {
                        completion(.failure(error))
                    }
                }
            }
    }

    private func triggerPendingIfNeeded() {
        guard !coordinator.pendingCandidates.isEmpty else { return }
        let nextSource = coordinator.pendingSourceLanguage
        let nextTarget = coordinator.pendingTargetLanguage ?? Locale.Language(identifier: "zh-Hans")
        if configuration != nil, configuration?.source == nextSource, configuration?.target == nextTarget {
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: nextSource, target: nextTarget)
        }
    }
}
#endif
