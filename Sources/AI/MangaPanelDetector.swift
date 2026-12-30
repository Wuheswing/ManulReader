import Foundation
import UIKit
import Vision

/// On-device manga panel detector for Guided Panel-by-Panel reading mode.
/// Combines Recursive X-Y Projection Cut (handles classic rectangular gutters cleanly)
/// with Apple Vision `VNDetectContoursRequest` fallback (handles diagonal/borderless layouts)
/// and sorts detected panels in authentic RTL (Japanese manga) or LTR (manhua/comics) reading order.
enum MangaPanelDetector {
    static func detectPanels(
        in image: UIImage,
        direction: ReadingDirection
    ) async -> [PanelRect] {
        let normalized = image.normalizedUpImage()
        return await Task.detached(priority: .userInitiated) {
            detectSynchronously(image: normalized, direction: direction)
        }.value
    }

    private static func detectSynchronously(
        image: UIImage,
        direction: ReadingDirection
    ) -> [PanelRect] {
        guard let cgImage = image.cgImage,
              let gray = GrayscaleBuffer(cgImage: cgImage, maxDimension: 480) else {
            return fallbackSweep(aspectRatio: image.size.width / max(1, image.size.height), direction: direction)
        }

        let isWhiteGutter = gray.medianBorderLuminance() > 128
        let outerRect = gray.tightContentBounds(isWhiteGutter: isWhiteGutter)

        // Stage 1: Recursive X-Y Projection Cut
        var rects = recursiveXYCut(
            buffer: gray,
            bounds: outerRect,
            isWhiteGutter: isWhiteGutter,
            depth: 0
        )

        // Tighten each box slightly around actual ink
        rects = rects.compactMap { box in
            let tightened = gray.tighten(rect: box, isWhiteGutter: isWhiteGutter, paddingFraction: 0.015)
            guard tightened.width >= 0.14, tightened.height >= 0.12 else { return nil }
            return tightened
        }

        // Stage 2: Vision Contour Fallback for diagonal/overlapping/full-bleed layouts
        if rects.count <= 1 {
            let contourBoxes = detectContours(cgImage: cgImage)
            if contourBoxes.count >= 2 {
                rects = contourBoxes
            }
        }

        // Merge overlapping/fragmented detections
        rects = mergeOverlapping(rects)

        // If still 0 or 1 full-page region, produce a smart guided sweep so tapping always works smoothly
        if rects.count <= 1 {
            let ratio = CGFloat(cgImage.width) / max(1, CGFloat(cgImage.height))
            return fallbackSweep(aspectRatio: ratio, direction: direction)
        }

        // Stage 3: Reading-Order Sort (Rows top→bottom, then RTL/LTR)
        let sorted = sortInReadingOrder(rects, direction: direction)
        return sorted.enumerated().map { idx, rect in
            PanelRect(rect: rect, readingOrder: idx)
        }
    }

    // MARK: - Recursive X-Y Projection Cut

    private static func recursiveXYCut(
        buffer: GrayscaleBuffer,
        bounds: CGRect,
        isWhiteGutter: Bool,
        depth: Int
    ) -> [CGRect] {
        guard depth < 6 else { return [bounds] }
        let minW: CGFloat = 0.16
        let minH: CGFloat = 0.16
        if bounds.width < minW && bounds.height < minH {
            return [bounds]
        }

        // Convert normalized rect to pixel bounds
        let x0 = max(0, Int(bounds.minX * CGFloat(buffer.width)))
        let x1 = min(buffer.width, Int(bounds.maxX * CGFloat(buffer.width)))
        let y0 = max(0, Int(bounds.minY * CGFloat(buffer.height)))
        let y1 = min(buffer.height, Int(bounds.maxY * CGFloat(buffer.height)))
        let bw = x1 - x0
        let bh = y1 - y0
        guard bw >= 24, bh >= 24 else { return [bounds] }

        // Check horizontal gutter valleys (avoid outer 7% edges so bleeding speech tails don't hide cuts)
        let innerX0 = x0 + Int(Double(bw) * 0.07)
        let innerX1 = x1 - Int(Double(bw) * 0.07)
        let hValleys = findValleys(
            start: y0,
            end: y1,
            minRun: max(4, bh / 75)
        ) { y in
            buffer.rowInkRatio(y: y, xStart: innerX0, xEnd: innerX1, isWhiteGutter: isWhiteGutter) < 0.032
        }

        if let bestH = selectBestCut(valleys: hValleys, start: y0, end: y1, minPartFraction: 0.16),
           bounds.height >= minH * 1.8 {
            let cutY = CGFloat(bestH) / CGFloat(buffer.height)
            let topRect = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: cutY - bounds.minY)
            let botRect = CGRect(x: bounds.minX, y: cutY, width: bounds.width, height: bounds.maxY - cutY)
            return recursiveXYCut(buffer: buffer, bounds: topRect, isWhiteGutter: isWhiteGutter, depth: depth + 1)
                + recursiveXYCut(buffer: buffer, bounds: botRect, isWhiteGutter: isWhiteGutter, depth: depth + 1)
        }

        // Check vertical gutter valleys
        let innerY0 = y0 + Int(Double(bh) * 0.07)
        let innerY1 = y1 - Int(Double(bh) * 0.07)
        let vValleys = findValleys(
            start: x0,
            end: x1,
            minRun: max(4, bw / 75)
        ) { x in
            buffer.colInkRatio(x: x, yStart: innerY0, yEnd: innerY1, isWhiteGutter: isWhiteGutter) < 0.032
        }

        if let bestV = selectBestCut(valleys: vValleys, start: x0, end: x1, minPartFraction: 0.16),
           bounds.width >= minW * 1.8 {
            let cutX = CGFloat(bestV) / CGFloat(buffer.width)
            let leftRect = CGRect(x: bounds.minX, y: bounds.minY, width: cutX - bounds.minX, height: bounds.height)
            let rightRect = CGRect(x: cutX, y: bounds.minY, width: bounds.maxX - cutX, height: bounds.height)
            return recursiveXYCut(buffer: buffer, bounds: leftRect, isWhiteGutter: isWhiteGutter, depth: depth + 1)
                + recursiveXYCut(buffer: buffer, bounds: rightRect, isWhiteGutter: isWhiteGutter, depth: depth + 1)
        }

        return [bounds]
    }

    private static func findValleys(
        start: Int,
        end: Int,
        minRun: Int,
        isEmpty: (Int) -> Bool
    ) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        var runStart: Int?

        for i in start..<end {
            if isEmpty(i) {
                if runStart == nil { runStart = i }
            } else if let s = runStart {
                if i - s >= minRun {
                    result.append(s...(i - 1))
                }
                runStart = nil
            }
        }
        if let s = runStart, end - s >= minRun {
            result.append(s...(end - 1))
        }
        return result
    }

    private static func selectBestCut(
        valleys: [ClosedRange<Int>],
        start: Int,
        end: Int,
        minPartFraction: Double
    ) -> Int? {
        let span = Double(end - start)
        let minMargin = Int(span * minPartFraction)
        let valid = valleys.filter { v in
            let mid = (v.lowerBound + v.upperBound) / 2
            return (mid - start) >= minMargin && (end - mid) >= minMargin
        }
        guard let widest = valid.max(by: { $0.count < $1.count }) else {
            return nil
        }
        return (widest.lowerBound + widest.upperBound) / 2
    }

    // MARK: - Vision Contour Refinement

    private static func detectContours(cgImage: CGImage) -> [CGRect] {
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1.6
        request.detectsDarkOnLight = true
        request.maximumImageDimension = 640

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else { return [] }
            var boxes: [CGRect] = []
            for contour in observation.topLevelContours {
                let raw = contour.normalizedPath.boundingBoxOfPath
                // Convert Vision bottom-left coords to UIKit top-left normalized coords
                let rect = CGRect(x: raw.minX, y: 1.0 - raw.maxY, width: raw.width, height: raw.height)
                let area = rect.width * rect.height
                if area >= 0.05 && area <= 0.80 && rect.width >= 0.16 && rect.height >= 0.14 {
                    boxes.append(rect.insetBy(dx: -0.015, dy: -0.015).clampedUnitRect())
                }
            }
            return boxes
        } catch {
            return []
        }
    }

    // MARK: - Overlap Merging & Reading Order

    private static func mergeOverlapping(_ input: [CGRect]) -> [CGRect] {
        var rects = input
        var didMerge = true
        while didMerge {
            didMerge = false
            outer: for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    let a = rects[i]
                    let b = rects[j]
                    let inter = a.intersection(b)
                    guard !inter.isNull && !inter.isEmpty else { continue }
                    let interArea = inter.width * inter.height
                    let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
                    let minArea = min(a.width * a.height, b.width * b.height)
                    let iou = unionArea > 0 ? interArea / unionArea : 0
                    let containment = minArea > 0 ? interArea / minArea : 0
                    if iou > 0.35 || containment > 0.75 {
                        rects[i] = a.union(b).clampedUnitRect()
                        rects.remove(at: j)
                        didMerge = true
                        break outer
                    }
                }
            }
        }
        return rects
    }

    private static func sortInReadingOrder(_ rects: [CGRect], direction: ReadingDirection) -> [CGRect] {
        let sortedByY = rects.sorted { $0.minY < $1.minY }
        var rows: [[CGRect]] = []

        for rect in sortedByY {
            if let rowIdx = rows.firstIndex(where: { row in
                guard let rep = row.first else { return false }
                let overlap = min(rep.maxY, rect.maxY) - max(rep.minY, rect.minY)
                return overlap > 0.42 * min(rep.height, rect.height)
            }) {
                rows[rowIdx].append(rect)
            } else {
                rows.append([rect])
            }
        }

        var ordered: [CGRect] = []
        for row in rows {
            if direction == .rightToLeft {
                ordered.append(contentsOf: row.sorted { $0.maxX > $1.maxX })
            } else {
                ordered.append(contentsOf: row.sorted { $0.minX < $1.minX })
            }
        }
        return ordered
    }

    private static func fallbackSweep(aspectRatio: CGFloat, direction: ReadingDirection) -> [PanelRect] {
        if aspectRatio > 1.15 {
            // Wide double-page spread: split right-half then left-half (RTL) or vice-versa
            let first = direction == .rightToLeft
                ? CGRect(x: 0.48, y: 0.0, width: 0.52, height: 1.0)
                : CGRect(x: 0.0, y: 0.0, width: 0.52, height: 1.0)
            let second = direction == .rightToLeft
                ? CGRect(x: 0.0, y: 0.0, width: 0.52, height: 1.0)
                : CGRect(x: 0.48, y: 0.0, width: 0.52, height: 1.0)
            return [
                PanelRect(rect: first, readingOrder: 0),
                PanelRect(rect: second, readingOrder: 1)
            ]
        } else {
            return [
                PanelRect(rect: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 0.54), readingOrder: 0),
                PanelRect(rect: CGRect(x: 0.0, y: 0.46, width: 1.0, height: 0.54), readingOrder: 1)
            ]
        }
    }
}

// MARK: - Lightweight Grayscale Buffer Helper

struct GrayscaleBuffer {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init?(cgImage: CGImage, maxDimension: Int) {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }
        let scale = min(1.0, Double(maxDimension) / Double(max(srcW, srcH)))
        let w = max(16, Int(Double(srcW) * scale))
        let h = max(16, Int(Double(srcH) * scale))

        var buffer = [UInt8](repeating: 255, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        self.width = w
        self.height = h
        self.pixels = buffer
    }

    func luminance(x: Int, y: Int) -> UInt8 {
        let cx = max(0, min(width - 1, x))
        let cy = max(0, min(height - 1, y))
        return pixels[cy * width + cx]
    }

    func medianBorderLuminance() -> Int {
        var samples: [UInt8] = []
        let stepX = max(1, width / 24)
        let stepY = max(1, height / 24)
        for x in stride(from: 0, to: width, by: stepX) {
            samples.append(luminance(x: x, y: 1))
            samples.append(luminance(x: x, y: height - 2))
        }
        for y in stride(from: 0, to: height, by: stepY) {
            samples.append(luminance(x: 1, y: y))
            samples.append(luminance(x: width - 2, y: y))
        }
        samples.sort()
        return Int(samples[samples.count / 2])
    }

    func isInk(lum: UInt8, isWhiteGutter: Bool) -> Bool {
        isWhiteGutter ? (lum < 215) : (lum > 42)
    }

    func rowInkRatio(y: Int, xStart: Int, xEnd: Int, isWhiteGutter: Bool) -> Double {
        let count = xEnd - xStart
        guard count > 0 else { return 0 }
        var ink = 0
        for x in xStart..<xEnd {
            if isInk(lum: luminance(x: x, y: y), isWhiteGutter: isWhiteGutter) { ink += 1 }
        }
        return Double(ink) / Double(count)
    }

    func colInkRatio(x: Int, yStart: Int, yEnd: Int, isWhiteGutter: Bool) -> Double {
        let count = yEnd - yStart
        guard count > 0 else { return 0 }
        var ink = 0
        for y in yStart..<yEnd {
            if isInk(lum: luminance(x: x, y: y), isWhiteGutter: isWhiteGutter) { ink += 1 }
        }
        return Double(ink) / Double(count)
    }

    func tightContentBounds(isWhiteGutter: Bool) -> CGRect {
        tighten(rect: CGRect(x: 0, y: 0, width: 1, height: 1), isWhiteGutter: isWhiteGutter, paddingFraction: 0.01)
    }

    func tighten(rect: CGRect, isWhiteGutter: Bool, paddingFraction: CGFloat) -> CGRect {
        let x0 = max(0, Int(rect.minX * CGFloat(width)))
        let x1 = min(width, Int(rect.maxX * CGFloat(width)))
        let y0 = max(0, Int(rect.minY * CGFloat(height)))
        let y1 = min(height, Int(rect.maxY * CGFloat(height)))

        var top = y0
        while top < y1 && rowInkRatio(y: top, xStart: x0, xEnd: x1, isWhiteGutter: isWhiteGutter) < 0.01 {
            top += 1
        }
        var bottom = y1 - 1
        while bottom > top && rowInkRatio(y: bottom, xStart: x0, xEnd: x1, isWhiteGutter: isWhiteGutter) < 0.01 {
            bottom -= 1
        }
        var left = x0
        while left < x1 && colInkRatio(x: left, yStart: top, yEnd: bottom + 1, isWhiteGutter: isWhiteGutter) < 0.01 {
            left += 1
        }
        var right = x1 - 1
        while right > left && colInkRatio(x: right, yStart: top, yEnd: bottom + 1, isWhiteGutter: isWhiteGutter) < 0.01 {
            right -= 1
        }

        if right <= left || bottom <= top {
            return rect
        }

        let normRect = CGRect(
            x: CGFloat(left) / CGFloat(width),
            y: CGFloat(top) / CGFloat(height),
            width: CGFloat(right - left + 1) / CGFloat(width),
            height: CGFloat(bottom - top + 1) / CGFloat(height)
        )
        return normRect.insetBy(dx: -paddingFraction, dy: -paddingFraction).clampedUnitRect()
    }
}

private extension CGRect {
    func clampedUnitRect() -> CGRect {
        let x = max(0, min(1, origin.x))
        let y = max(0, min(1, origin.y))
        let w = max(0.01, min(1 - x, size.width))
        let h = max(0.01, min(1 - y, size.height))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
