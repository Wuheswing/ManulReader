import SwiftUI
import UIKit

struct ManulPalette {
    let background: Color
    let surface: Color
    let shelfLedgeTop: Color
    let shelfLedgeBottom: Color
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let subtleBorder: Color
    let preferredColorScheme: ColorScheme?

    static func palette(for appearance: ReaderAppearance) -> ManulPalette {
        switch appearance {
        case .darkStudy:
            return ManulPalette(
                background: Color(hex: "#121214"),
                surface: Color(hex: "#1C1C20"),
                shelfLedgeTop: Color(hex: "#2B2724"),
                shelfLedgeBottom: Color(hex: "#181614"),
                primaryText: Color(hex: "#F5F2EB"),
                secondaryText: Color(hex: "#A59E94"),
                accent: Color(hex: "#C9553E"),
                subtleBorder: Color.white.opacity(0.08),
                preferredColorScheme: .dark
            )
        case .paperLight:
            return ManulPalette(
                background: Color(hex: "#F7F5F1"),
                surface: Color.white,
                shelfLedgeTop: Color(hex: "#E5DDD0"),
                shelfLedgeBottom: Color(hex: "#CFC4B3"),
                primaryText: Color(hex: "#1F1D1A"),
                secondaryText: Color(hex: "#787066"),
                accent: Color(hex: "#C9553E"),
                subtleBorder: Color.black.opacity(0.07),
                preferredColorScheme: .light
            )
        case .warmSepia:
            return ManulPalette(
                background: Color(hex: "#EFE8D8"),
                surface: Color(hex: "#F7F2E6"),
                shelfLedgeTop: Color(hex: "#D5C6AE"),
                shelfLedgeBottom: Color(hex: "#B8A58B"),
                primaryText: Color(hex: "#2C241E"),
                secondaryText: Color(hex: "#796857"),
                accent: Color(hex: "#B24C34"),
                subtleBorder: Color(hex: "#2C241E").opacity(0.10),
                preferredColorScheme: .light
            )
        case .system:
            return ManulPalette(
                background: Color(uiColor: .systemGroupedBackground),
                surface: Color(uiColor: .secondarySystemGroupedBackground),
                shelfLedgeTop: Color(uiColor: .tertiarySystemFill),
                shelfLedgeBottom: Color(uiColor: .quaternarySystemFill),
                primaryText: Color.primary,
                secondaryText: Color.secondary,
                accent: Color(hex: "#C9553E"),
                subtleBorder: Color.primary.opacity(0.08),
                preferredColorScheme: nil
            )
        }
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((value >> 16) & 0xFF) / 255.0
            g = Double((value >> 8) & 0xFF) / 255.0
            b = Double(value & 0xFF) / 255.0
        default:
            r = 0.2; g = 0.2; b = 0.22
        }
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Physical 3D Book Spine Card

struct BookSpineCardView: View {
    let book: MangaBook
    let palette: ManulPalette
    var showAsSpineView: Bool = true

    private var coverUIImage: UIImage? {
        guard let path = book.coverImagePath,
              FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return UIImage(contentsOfFile: path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let spineW = showAsSpineView ? book.spineThicknessPoints : 0
                let edgeW: CGFloat = showAsSpineView ? max(3, spineW * 0.35) : 0
                let coverW = max(60, geo.size.width - spineW - edgeW)
                let isRTL = (book.preferredDirection == .rightToLeft)

                ZStack(alignment: .bottom) {
                    HStack(spacing: 0) {
                        if showAsSpineView && !isRTL {
                            physicalSpineStrip(width: spineW, height: geo.size.height)
                        } else if showAsSpineView && isRTL {
                            paperPagesEdge(width: edgeW, height: geo.size.height)
                        }

                        coverArt(width: coverW, height: geo.size.height)

                        if showAsSpineView && !isRTL {
                            paperPagesEdge(width: edgeW, height: geo.size.height)
                        } else if showAsSpineView && isRTL {
                            physicalSpineStrip(width: spineW, height: geo.size.height)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: Color.black.opacity(0.32), radius: 8, x: isRTL ? -3 : 3, y: 6)
                }
            }
            .aspectRatio(0.72, contentMode: .fit)

            VStack(alignment: .leading, spacing: 3) {
                Text(book.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 5) {
                    Text(book.format.label)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(palette.accent.opacity(0.16), in: Capsule())
                        .foregroundStyle(palette.accent)

                    Text("\(book.effectiveTotalPages)页")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.secondaryText)

                    if book.overallProgress > 0.01 {
                        Spacer(minLength: 2)
                        Text("\(Int(book.overallProgress * 100))%")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
    }

    private func physicalSpineStrip(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hex: book.spineHexColor).opacity(0.88),
                    Color(hex: book.spineHexColor),
                    Color.black.opacity(0.55)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            // Subtle foil accent band on spine
            VStack {
                Spacer()
                Rectangle()
                    .fill(Color(hex: book.accentHexColor).opacity(0.85))
                    .frame(height: max(3, height * 0.025))
                    .padding(.bottom, height * 0.14)
            }
            // Spine crease highlight
            HStack {
                Spacer()
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 1)
            }
        }
        .frame(width: width, height: height)
    }

    private func paperPagesEdge(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hex: "#EDE7DA"),
                    Color(hex: "#CFC5B2"),
                    Color(hex: "#E5DEC9")
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .frame(width: width, height: height - 4)
        .padding(.vertical, 2)
    }

    private func coverArt(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let img = coverUIImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(hex: book.spineHexColor),
                            Color(hex: book.spineHexColor).opacity(0.75),
                            Color(hex: "#18181B")
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 10) {
                        Image(systemName: book.sourceType.systemImage)
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(.white.opacity(0.45))
                        Text(book.title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(hex: "#F5F2EB"))
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .padding(.horizontal, 10)
                    }
                }
                .frame(width: width, height: height)
            }

            // Reading progress micro-bar along bottom edge
            if book.overallProgress > 0.01 {
                GeometryReader { pGeo in
                    VStack {
                        Spacer()
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.35)).frame(height: 3)
                            Rectangle()
                                .fill(Color(hex: book.accentHexColor))
                                .frame(width: pGeo.size.width * book.overallProgress, height: 3)
                        }
                    }
                }
            }

            // Top-left source badge
            VStack {
                HStack {
                    Spacer()
                    if book.sourceType != .local {
                        Image(systemName: book.sourceType.systemImage)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(6)
                    }
                }
                Spacer()
            }
        }
        .frame(width: width, height: height)
        .overlay(
            Rectangle()
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        )
    }
}

// MARK: - Toast Overlay

struct ManulToastBanner: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial.opacity(0.95), in: Capsule())
        .background(Color.black.opacity(0.65), in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .padding(.horizontal, 20)
    }
}
