import SwiftUI
import UIKit

/// Hardware-accelerated `UIScrollView` comic canvas supporting:
/// - Smooth 1x–4x pinch-to-zoom & double-tap zoom
/// - Single page OR iPad landscape dual-page spread (RTL / LTR)
/// - Real-time Before/After Split-View mask for AI Restoration comparison
/// - Guided Panel Camera smooth animated zoom/pan framing
/// - Vector-crisp SwiftUI translation bubbles moving identically with image zoom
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

        let hosting = UIHostingController(rootView: BubbleOverlayLayerView(bubbles: [], onToggleOriginal: { _ in }))
        hosting.view.backgroundColor = .clear
        hosting.view.isUserInteractionEnabled = true
        container.addSubview(hosting.view)

        context.coordinator.scrollView = scrollView
        context.coordinator.contentContainer = container
        context.coordinator.imageView = imageView
        context.coordinator.originalImageView = originalOverlayView
        context.coordinator.dividerLine = dividerLine
        context.coordinator.bubbleHost = hosting

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(singleTap)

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

        let imageChanged = (coord.lastComposedSignature != Self.imageSignature(primaryImage, secondaryImage))
        coord.imageView?.image = composedImage
        coord.lastComposedSignature = Self.imageSignature(primaryImage, secondaryImage)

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
                coord.bubbleHost?.view.frame = CGRect(origin: .zero, size: fitted)
                scrollView.contentSize = fitted
                coord.centerContent()
            }
        }

        // Update Before/After AI split comparison overlay
        if let orig = comparisonOriginalImage, secondaryImage == nil, let containerSize = coord.contentContainer?.bounds.size, containerSize.width > 10 {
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

        // Update vector translation bubbles overlay
        coord.bubbleHost?.rootView = BubbleOverlayLayerView(
            bubbles: secondaryImage == nil ? bubbles : [],
            onToggleOriginal: onToggleBubbleOriginal
        )
        coord.bubbleHost?.view.isHidden = bubbles.isEmpty || secondaryImage != nil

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
        return CGSize(width: floor(imageSize.width * ratio), height: floor(imageSize.height * ratio))
    }

    private static func composeSpread(primary: UIImage, secondary: UIImage, direction: ReadingDirection) -> UIImage {
        let h = max(primary.size.height, secondary.size.height)
        let leftImg = (direction == .rightToLeft) ? secondary : primary
        let rightImg = (direction == .rightToLeft) ? primary : secondary
        let leftW = leftImg.size.width * (h / max(1, leftImg.size.height))
        let rightW = rightImg.size.width * (h / max(1, rightImg.size.height))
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

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomablePageCanvas
        weak var scrollView: UIScrollView?
        var contentContainer: UIView?
        var imageView: UIImageView?
        var originalImageView: UIImageView?
        var dividerLine: UIView?
        var bubbleHost: UIHostingController<BubbleOverlayLayerView>?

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
            // Add comfortable 8% margin around focused panel
            let padded = rawRect.insetBy(dx: -rawRect.width * 0.08, dy: -rawRect.height * 0.08)
            scrollView.zoom(to: padded, animated: animated)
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
            let w = max(1, scrollView.bounds.width)
            let relX = loc.x / w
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
