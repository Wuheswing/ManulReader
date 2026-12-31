import SwiftUI
import UIKit

/// Hardware-accelerated `UIScrollView` comic canvas supporting:
/// - Smooth 1x–4x pinch-to-zoom & double-tap zoom
/// - Single page OR iPad landscape dual-page spread (RTL / LTR)
/// - Real-time Before/After Split-View mask for AI Restoration comparison
/// - Guided Panel Camera smooth animated zoom/pan framing
/// - Pure UIKit CoreGraphics speech bubble translation overlay (zero unparented `UIHostingController` crash risk)
struct ZoomablePageCanvas: UIViewRepresentable {
    let primaryImage: UIImage
    let secondaryImage: UIImage?
    let direction: ReadingDirection
    /// Optional raw image shown on the left side of the split divider when comparing AI restoration
    let comparisonOriginalImage: UIImage?
    let comparisonSplitRatio: CGFloat
    let activePanelRect: CGRect?
    let bubbles: [BubbleOverlay]
    let onToggleBubbleOriginal: (String) -> Void
    let onTapLeft: () -> Void
    let onTapCenter: () -> Void
    let onTapRight: () -> Void
    let onPageTurn: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .clear

        let container = UIView()
        container.backgroundColor = .clear
        scrollView.addSubview(container)

        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = false
        container.addSubview(imageView)

        let originalOverlayView = UIImageView()
        originalOverlayView.contentMode = .scaleAspectFit
        originalOverlayView.isUserInteractionEnabled = false
        originalOverlayView.isHidden = true
        container.addSubview(originalOverlayView)

        let dividerLine = UIView()
        dividerLine.backgroundColor = UIColor(red: 0.79, green: 0.33, blue: 0.24, alpha: 0.95)
        dividerLine.isHidden = true
        dividerLine.isUserInteractionEnabled = false
        container.addSubview(dividerLine)

        let bubbleView = BubbleOverlayCanvasUIView()
        bubbleView.backgroundColor = .clear
        bubbleView.isOpaque = false
        bubbleView.isHidden = true
        container.addSubview(bubbleView)

        context.coordinator.scrollView = scrollView
        context.coordinator.contentContainer = container
        context.coordinator.imageView = imageView
        context.coordinator.originalImageView = originalOverlayView
        context.coordinator.dividerLine = dividerLine
        context.coordinator.bubbleOverlayView = bubbleView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(singleTap)

        // The fitted image has no scrollable overflow. Observe the drag directly.
        let turn = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.turnPage(_:)))
        turn.maximumNumberOfTouches = 1
        turn.delegate = context.coordinator
        scrollView.addGestureRecognizer(turn)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        let coord = context.coordinator
        coord.parent = self

        let composedImage: UIImage
        if let secondary = secondaryImage {
            composedImage = Self.composeSpread(primary: primaryImage, secondary: secondary, direction: direction)
        } else {
            composedImage = primaryImage
        }

        let signature = Self.imageSignature(primaryImage, secondaryImage)
        let imageChanged = (coord.lastComposedSignature != signature)
        coord.imageView?.image = composedImage
        coord.lastComposedSignature = signature

        // Layout container matching fitted aspect ratio inside scrollView bounds
        let boundsSize = scrollView.bounds.size
        if boundsSize.width > 10 && boundsSize.height > 10 {
            let fitted = Self.aspectFitSize(imageSize: composedImage.size, inside: boundsSize)
            if coord.lastFittedSize != fitted || coord.lastBoundsSize != boundsSize || imageChanged {
                coord.lastFittedSize = fitted
                coord.lastBoundsSize = boundsSize
                if activePanelRect == nil {
                    scrollView.setZoomScale(1.0, animated: false)
                }
                coord.contentContainer?.frame = CGRect(origin: .zero, size: fitted)
                coord.imageView?.frame = CGRect(origin: .zero, size: fitted)
                coord.originalImageView?.frame = CGRect(origin: .zero, size: fitted)
                coord.bubbleOverlayView?.frame = CGRect(origin: .zero, size: fitted)
                scrollView.contentSize = fitted
                coord.centerContent()
            }
        }

        // Update Before/After AI split comparison overlay
        if let orig = comparisonOriginalImage,
           secondaryImage == nil,
           let containerSize = coord.contentContainer?.bounds.size,
           containerSize.width > 10 {
            coord.originalImageView?.image = orig
            coord.originalImageView?.isHidden = false
            let splitX = containerSize.width * min(0.98, max(0.02, comparisonSplitRatio))
            let maskLayer = CALayer()
            maskLayer.backgroundColor = UIColor.black.cgColor
            maskLayer.frame = CGRect(x: 0, y: 0, width: splitX, height: containerSize.height)
            coord.originalImageView?.layer.mask = maskLayer

            coord.dividerLine?.isHidden = false
            coord.dividerLine?.frame = CGRect(x: splitX - 1.25, y: 0, width: 2.5, height: containerSize.height)
        } else {
            coord.originalImageView?.isHidden = true
            coord.originalImageView?.layer.mask = nil
            coord.dividerLine?.isHidden = true
        }

        // Update native CoreGraphics speech bubble translation overlay
        let activeBubbles = (secondaryImage == nil) ? bubbles : []
        coord.bubbleOverlayView?.bubbles = activeBubbles
        coord.bubbleOverlayView?.onToggleOriginal = onToggleBubbleOriginal
        coord.bubbleOverlayView?.isHidden = activeBubbles.isEmpty
        coord.bubbleOverlayView?.setNeedsDisplay()

        // Animate guided panel camera smoothly if panel rect changed
        if coord.lastPanelRect != activePanelRect {
            coord.lastPanelRect = activePanelRect
            coord.applyPanelFocus(activePanelRect, animated: true)
        }
    }

    private static func imageSignature(_ a: UIImage, _ b: UIImage?) -> Int {
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(a))
        if let b { hasher.combine(ObjectIdentifier(b)) }
        return hasher.finalize()
    }

    private static func aspectFitSize(imageSize: CGSize, inside container: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0 else { return container }
        let ratio = min(container.width / imageSize.width, container.height / imageSize.height)
        return CGSize(width: max(1, floor(imageSize.width * ratio)), height: max(1, floor(imageSize.height * ratio)))
    }

    private static func composeSpread(primary: UIImage, secondary: UIImage, direction: ReadingDirection) -> UIImage {
        let rawH = max(primary.size.height, secondary.size.height)
        guard rawH > 0 else { return primary }
        let h = min(2600, rawH)
        let leftImg = (direction == .rightToLeft) ? secondary : primary
        let rightImg = (direction == .rightToLeft) ? primary : secondary
        let leftW = max(1, leftImg.size.width * (h / max(1, leftImg.size.height)))
        let rightW = max(1, rightImg.size.width * (h / max(1, rightImg.size.height)))
        let gap: CGFloat = 2
        let total = CGSize(width: leftW + rightW + gap, height: h)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: total, format: format).image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: total))
            leftImg.draw(in: CGRect(x: 0, y: 0, width: leftW, height: h))
            rightImg.draw(in: CGRect(x: leftW + gap, y: 0, width: rightW, height: h))
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomablePageCanvas
        weak var scrollView: UIScrollView?
        var contentContainer: UIView?
        var imageView: UIImageView?
        var originalImageView: UIImageView?
        var dividerLine: UIView?
        var bubbleOverlayView: BubbleOverlayCanvasUIView?

        var lastComposedSignature: Int = 0
        var lastFittedSize: CGSize = .zero
        var lastBoundsSize: CGSize = .zero
        var lastPanelRect: CGRect?

        init(parent: ZoomablePageCanvas) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            contentContainer
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerContent()
        }

        func centerContent() {
            guard let scrollView else { return }
            let offsetX = max((scrollView.bounds.size.width - scrollView.contentSize.width) * 0.5, 0)
            let offsetY = max((scrollView.bounds.size.height - scrollView.contentSize.height) * 0.5, 0)
            scrollView.contentInset = UIEdgeInsets(top: offsetY, left: offsetX, bottom: offsetY, right: offsetX)
        }

        func applyPanelFocus(_ normRect: CGRect?, animated: Bool) {
            guard let scrollView, let content = contentContainer, content.bounds.width > 10 else { return }
            guard let normRect else {
                scrollView.setZoomScale(1.0, animated: animated)
                centerContent()
                return
            }

            let rawRect = CGRect(
                x: normRect.minX * content.bounds.width,
                y: normRect.minY * content.bounds.height,
                width: max(20, normRect.width * content.bounds.width),
                height: max(20, normRect.height * content.bounds.height)
            )
            let padded = rawRect.insetBy(dx: -rawRect.width * 0.08, dy: -rawRect.height * 0.08)
            scrollView.zoom(to: padded, animated: animated)
        }

        private var canTurn: Bool {
            guard let scrollView else { return false }
            return !scrollView.isZooming && !scrollView.isZoomBouncing &&
                scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            canTurn
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === scrollView?.panGestureRecognizer || other === scrollView?.pinchGestureRecognizer
        }

        @objc func turnPage(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, canTurn, let view = scrollView else { return }
            let drag = pan.translation(in: view)
            let speed = pan.velocity(in: view)
            guard let forward = parent.direction.pageTurn(translation: drag, velocity: speed) else { return }
            parent.onPageTurn(forward)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: contentContainer)
                let size = CGSize(
                    width: scrollView.bounds.width / 2.2,
                    height: scrollView.bounds.height / 2.2
                )
                let zoomRect = CGRect(
                    x: point.x - size.width * 0.5,
                    y: point.y - size.height * 0.5,
                    width: size.width,
                    height: size.height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            let loc = gesture.location(in: scrollView)
            // Let bubble tap recognizer handle direct taps on translation bubbles
            if let bubbleView = bubbleOverlayView, !bubbleView.isHidden {
                let pt = gesture.location(in: bubbleView)
                if bubbleView.hitBubbleID(at: pt) != nil {
                    return
                }
            }
            let w = max(1, scrollView.bounds.width)
            let relX = (loc.x - scrollView.bounds.minX) / w
            if relX < 0.30 {
                parent.onTapLeft()
            } else if relX > 0.70 {
                parent.onTapRight()
            } else {
                parent.onTapCenter()
            }
        }
    }
}

// MARK: - Pure UIKit CoreGraphics Speech Bubble Overlay

final class BubbleOverlayCanvasUIView: UIView {
    var bubbles: [BubbleOverlay] = []
    var onToggleOriginal: ((String) -> Void)?

    private static let verticalPunctuation: [Character: String] = [
        "…": "︙",
        "⋯": "︙",
        "—": "︱",
        "–": "︱",
        "-": "︱",
        "「": "﹁",
        "」": "﹂",
        "『": "﹃",
        "』": "﹄",
        "“": "﹁",
        "”": "﹂",
        "（": "︵",
        "）": "︶",
        "(": "︵",
        ")": "︶",
        "《": "︽",
        "》": "︾",
        "〈": "︿",
        "〉": "﹀",
        "，": "︑",
        ",": "︑",
        "、": "︑",
        "。": "︒",
        ".": "︒",
        "〜": "｜",
        "~": "｜"
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleBubbleTap(_:)))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func rect(for bubble: BubbleOverlay) -> CGRect {
        let w = max(28, bubble.normalizedRect.width * bounds.width)
        let h = max(24, bubble.normalizedRect.height * bounds.height)
        let cx = bubble.normalizedRect.midX * bounds.width
        let cy = bubble.normalizedRect.midY * bounds.height
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    func hitBubbleID(at point: CGPoint) -> String? {
        for bubble in bubbles.reversed() {
            if rect(for: bubble).contains(point) {
                return bubble.id
            }
        }
        return nil
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, !bubbles.isEmpty else { return false }
        return hitBubbleID(at: point) != nil
    }

    @objc private func handleBubbleTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: self)
        if let hitID = hitBubbleID(at: pt) {
            onToggleOriginal?(hitID)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 10, bounds.height > 10 else {
            return
        }

        for bubble in bubbles {
            let box = self.rect(for: bubble)
            let cornerRadius = min(box.width, box.height) * 0.24
            let path = UIBezierPath(roundedRect: box, cornerRadius: cornerRadius)

            let fill = UIColor(
                red: bubble.backgroundRed,
                green: bubble.backgroundGreen,
                blue: bubble.backgroundBlue,
                alpha: bubble.showOriginal ? 0.14 : 0.96
            )
            let ink = bubble.isDarkBackground ? UIColor(white: 0.96, alpha: 1.0) : UIColor(white: 0.08, alpha: 1.0)

            ctx.saveGState()
            if !bubble.showOriginal {
                ctx.setShadow(offset: .zero, blur: 4, color: fill.withAlphaComponent(0.7).cgColor)
            }
            fill.setFill()
            path.fill()
            ctx.restoreGState()

            if bubble.showOriginal {
                ctx.saveGState()
                UIColor(red: 0.79, green: 0.33, blue: 0.24, alpha: 0.95).setStroke()
                path.lineWidth = 1.5
                let dash: [CGFloat] = [4, 3]
                path.setLineDash(dash, count: 2, phase: 0)
                path.stroke()
                ctx.restoreGState()
            } else {
                let inner = box.insetBy(dx: box.width * 0.07, dy: box.height * 0.06)
                if bubble.isVertical {
                    drawVerticalCJK(text: bubble.displayText, in: inner, color: ink)
                } else {
                    drawHorizontalText(text: bubble.displayText, in: inner, color: ink)
                }
            }
        }
    }

    private func drawHorizontalText(text: String, in rect: CGRect, color: UIColor) {
        let chars = max(1, text.count)
        let area = max(400, rect.width * rect.height)
        var fontSize = min(22, max(8.5, sqrt(area / CGFloat(chars) * 0.78)))

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 1.5

        var chosenAttrs: [NSAttributedString.Key: Any] = [:]
        var drawSize: CGSize = rect.size

        while fontSize >= 8.0 {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color,
                .paragraphStyle: para
            ]
            let bounding = (text as NSString).boundingRect(
                with: CGSize(width: rect.width, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
            chosenAttrs = attrs
            drawSize = bounding.size
            if bounding.height <= rect.height + 2 || fontSize <= 8.5 {
                break
            }
            fontSize -= 1.0
        }

        let targetY = rect.midY - min(rect.height, drawSize.height) / 2.0
        let drawRect = CGRect(x: rect.minX, y: max(rect.minY, targetY), width: rect.width, height: min(rect.height, drawSize.height + 2))
        (text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: chosenAttrs, context: nil)
    }

    private func drawVerticalCJK(text: String, in rect: CGRect, color: UIColor) {
        let glyphs: [String] = text
            .replacingOccurrences(of: "\n", with: "")
            .map { ch in Self.verticalPunctuation[ch] ?? String(ch) }
        guard !glyphs.isEmpty, rect.width > 6, rect.height > 6 else { return }

        var fontSize: CGFloat = 22
        var columns: [[String]] = [glyphs]

        for candidate in stride(from: CGFloat(22), through: CGFloat(8), by: -1.0) {
            let stepY = candidate * 1.12
            let stepX = candidate * 1.24
            let rowsPerCol = max(1, Int(floor(rect.height / stepY)))
            let maxCols = max(1, Int(floor(rect.width / stepX)))
            let cols = stride(from: 0, to: glyphs.count, by: rowsPerCol).map {
                Array(glyphs[$0..<min($0 + rowsPerCol, glyphs.count)])
            }
            fontSize = candidate
            columns = cols
            if cols.count <= maxCols {
                break
            }
        }

        let colStep = fontSize * 1.22
        let rowStep = fontSize * 1.10
        let totalW = CGFloat(columns.count) * colStep
        let startRightX = rect.midX + totalW / 2.0 - colStep
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: color
        ]

        for (colIdx, colChars) in columns.enumerated() {
            let x = startRightX - CGFloat(colIdx) * colStep
            let totalH = CGFloat(colChars.count) * rowStep
            let startY = rect.midY - totalH / 2.0
            for (rowIdx, glyph) in colChars.enumerated() {
                let y = startY + CGFloat(rowIdx) * rowStep
                let charRect = CGRect(x: x, y: y, width: colStep, height: rowStep)
                (glyph as NSString).draw(in: charRect, withAttributes: attrs)
            }
        }
    }
}
