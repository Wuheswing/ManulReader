import SwiftUI

/// Renders in-place translated speech bubble overlays over a manga page.
/// Supports authentic Japanese-style vertical CJK typesetting (right-to-left columns + vertical punctuation)
/// and horizontal Western comic typesetting with feathered bubble-background masking.
struct BubbleOverlayLayerView: View {
    let bubbles: [BubbleOverlay]
    let onToggleOriginal: (String) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(bubbles) { bubble in
                    let rect = CGRect(
                        x: bubble.normalizedRect.minX * geo.size.width,
                        y: bubble.normalizedRect.minY * geo.size.height,
                        width: max(28, bubble.normalizedRect.width * geo.size.width),
                        height: max(24, bubble.normalizedRect.height * geo.size.height)
                    )
                    BubblePatchView(bubble: bubble, size: rect.size)
                        .position(x: rect.midX, y: rect.midY)
                        .onTapGesture {
                            onToggleOriginal(bubble.id)
                        }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

private struct BubblePatchView: View {
    let bubble: BubbleOverlay
    let size: CGSize

    private var fillColor: Color {
        Color(red: bubble.backgroundRed, green: bubble.backgroundGreen, blue: bubble.backgroundBlue)
    }

    private var inkColor: Color {
        bubble.isDarkBackground ? Color(white: 0.96) : Color(white: 0.08)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: min(size.width, size.height) * 0.24, style: .continuous)
                .fill(fillColor.opacity(bubble.showOriginal ? 0.14 : 0.96))
                .shadow(color: fillColor.opacity(bubble.showOriginal ? 0 : 0.7), radius: 3)

            if !bubble.showOriginal {
                if bubble.isVertical {
                    VerticalCJKTextView(
                        text: bubble.displayText,
                        containerSize: CGSize(width: max(18, size.width * 0.88), height: max(18, size.height * 0.90)),
                        inkColor: inkColor
                    )
                } else {
                    Text(bubble.displayText)
                        .font(.system(size: horizontalFontSize, weight: .semibold))
                        .foregroundStyle(inkColor)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.45)
                        .lineSpacing(1.5)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                        .frame(width: size.width, height: size.height)
                }
            } else {
                // Subtle outline indicating raw text mode; tap again to restore Chinese
                RoundedRectangle(cornerRadius: min(size.width, size.height) * 0.24, style: .continuous)
                    .strokeBorder(Color(hex: "#C9553E"), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var horizontalFontSize: CGFloat {
        let chars = max(1, bubble.displayText.count)
        let area = max(400, size.width * size.height)
        let estimated = sqrt(area / CGFloat(chars) * 0.78)
        return min(22, max(8.5, estimated))
    }
}

/// True right-to-left vertical column typesetting with vertical CJK punctuation substitution.
struct VerticalCJKTextView: View {
    let text: String
    let containerSize: CGSize
    let inkColor: Color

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

    var body: some View {
        let layout = computeVerticalLayout()
        // Reverse columns so column 0 renders on the RIGHT side (authentic Japanese manga reading flow)
        HStack(alignment: .top, spacing: layout.columnSpacing) {
            ForEach(Array(layout.columns.reversed().enumerated()), id: \.offset) { _, colChars in
                VStack(spacing: layout.rowSpacing) {
                    ForEach(Array(colChars.enumerated()), id: \.offset) { _, glyph in
                        Text(glyph)
                            .font(.system(size: layout.fontSize, weight: .semibold))
                            .foregroundStyle(inkColor)
                            .frame(width: layout.fontSize * 1.05, height: layout.fontSize * 1.08)
                    }
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .center)
        .clipped()
    }

    private struct VerticalLayout {
        let columns: [[String]]
        let fontSize: CGFloat
        let columnSpacing: CGFloat
        let rowSpacing: CGFloat
    }

    private func computeVerticalLayout() -> VerticalLayout {
        let glyphs: [String] = text
            .replacingOccurrences(of: "\n", with: "")
            .map { ch in
                Self.verticalPunctuation[ch] ?? String(ch)
            }
        guard !glyphs.isEmpty else {
            return VerticalLayout(columns: [], fontSize: 12, columnSpacing: 2, rowSpacing: 1)
        }

        // Solve for the largest font size that fits comfortably inside the speech bubble
        var bestFont: CGFloat = 9
        var bestCols: [[String]] = [glyphs]
        for candidate in stride(from: CGFloat(22), through: CGFloat(8), by: -1.0) {
            let stepY = candidate * 1.10
            let stepX = candidate * 1.24
            let rowsPerCol = max(1, Int(floor(containerSize.height / stepY)))
            let maxCols = max(1, Int(floor(containerSize.width / stepX)))
            if rowsPerCol * maxCols >= glyphs.count {
                bestFont = candidate
                bestCols = chunk(glyphs, size: rowsPerCol)
                break
            }
            if candidate == 8 {
                bestFont = 8
                bestCols = chunk(glyphs, size: max(1, rowsPerCol))
            }
        }

        return VerticalLayout(
            columns: bestCols,
            fontSize: bestFont,
            columnSpacing: max(1.0, bestFont * 0.18),
            rowSpacing: max(0.0, bestFont * 0.04)
        )
    }

    private func chunk(_ items: [String], size: Int) -> [[String]] {
        guard size > 0 else { return [items] }
        return stride(from: 0, to: items.count, by: size).map {
            Array(items[$0..<min($0 + size, items.count)])
        }
    }
}
