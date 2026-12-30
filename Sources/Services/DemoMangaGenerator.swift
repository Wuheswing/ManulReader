import Foundation
import UIKit

/// Procedurally renders two rich offline demo manga volumes via CoreGraphics on first launch:
/// 1. 《夜行书屋》第一话 — Crisp Japanese RTL manga panels + vertical Japanese speech bubbles + 1 wide spread
/// 2. 《星海旧刊》1987 珍藏扫描版 — Yellowed noisy vintage scan + English speech bubbles for instant AI enhance & translate testing
enum DemoMangaGenerator {
    static let book1ID = UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!
    static let book2ID = UUID(uuidString: "A2000000-0000-4000-8000-000000000002")!

    static func ensureDemoBooksExist() -> [MangaBook] {
        let root = LocalArchiveService.demoBooksDirectory
        let b1Dir = root.appendingPathComponent("night_bookshop_ch1", isDirectory: true)
        let b2Dir = root.appendingPathComponent("star_sea_1987", isDirectory: true)

        if !FileManager.default.fileExists(atPath: b1Dir.appendingPathComponent("006.jpg").path) {
            generateNightBookshop(in: b1Dir)
        }
        if !FileManager.default.fileExists(atPath: b2Dir.appendingPathComponent("006.jpg").path) {
            generateVintageStarSea(in: b2Dir)
        }

        let b1Chapter = MangaChapter(
            id: UUID(uuidString: "B1000000-0000-4000-8000-000000000001")!,
            title: "第一话 · 午夜旧书店",
            format: .demo,
            sourceType: .local,
            remotePath: b1Dir.path,
            localRelativePath: "DemoManga/night_bookshop_ch1",
            totalPages: 6,
            isDownloadedOffline: true
        )

        let book1 = MangaBook(
            id: book1ID,
            title: "夜行书屋（分镜/日文生肉演示）",
            author: "漫糯内置演示",
            summary: "包含清晰日漫分格线、竖排日语对白气泡与跨页宽幅画面，开箱即可体验「智能逐格分镜导读」「日漫右翻双页拼合」与「生肉气泡原位翻译」。",
            tags: ["演示", "日漫", "分镜", "生肉翻译"],
            format: .demo,
            sourceType: .local,
            spineHexColor: "#263238",
            accentHexColor: "#C9553E",
            coverImagePath: b1Dir.appendingPathComponent("001.jpg").path,
            totalPages: 6,
            preferredDirection: .rightToLeft,
            currentChapterIndex: 0,
            chapters: [b1Chapter],
            isDemo: true
        )

        let b2Chapter = MangaChapter(
            id: UUID(uuidString: "B2000000-0000-4000-8000-000000000001")!,
            title: "Vol.1 · 泛黄老漫扫描样张",
            format: .demo,
            sourceType: .local,
            remotePath: b2Dir.path,
            localRelativePath: "DemoManga/star_sea_1987",
            totalPages: 6,
            isDownloadedOffline: true
        )

        let book2 = MangaBook(
            id: book2ID,
            title: "星海旧刊 1987（AI修复演示）",
            author: "漫糯内置演示",
            summary: "模拟早期泛黄、低对比度与噪点老漫扫描页，并带有英文对白气泡。进入阅读器开启「泛黄纸底漂白」或「老漫去噪锐化」，拖动分屏滑杆即可实时对比。",
            tags: ["演示", "老漫修复", "美漫", "英译"],
            format: .demo,
            sourceType: .local,
            spineHexColor: "#5C442E",
            accentHexColor: "#D99B43",
            coverImagePath: b2Dir.appendingPathComponent("001.jpg").path,
            totalPages: 6,
            preferredDirection: .leftToRight,
            currentChapterIndex: 0,
            chapters: [b2Chapter],
            isDemo: true
        )

        return [book1, book2]
    }

    // MARK: - Book 1: Night Bookshop (Japanese RTL)

    private static func generateNightBookshop(in dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = CGSize(width: 1200, height: 1700)

        saveJPEG(renderNightCover(size: size), to: dir.appendingPathComponent("001.jpg"))
        saveJPEG(renderNightPanelPage(
            size: size,
            pageNum: 2,
            topBubble: "待って！\n誰かいるの？",
            rightBubble: "この本屋…\n閉まったはず",
            leftBubble: "光が漏れてる！"
        ), to: dir.appendingPathComponent("002.jpg"))
        saveJPEG(renderNightPanelPage(
            size: size,
            pageNum: 3,
            topBubble: "いらっしゃい\n夜の旅人よ",
            rightBubble: "古い漫画が\n呼んでいる",
            leftBubble: "ページを開け"
        ), to: dir.appendingPathComponent("003.jpg"))
        // Wide double-page spread (1.42 aspect) to demonstrate auto wide-spread detection
        saveJPEG(renderWideSpread(size: CGSize(width: 2400, height: 1680)), to: dir.appendingPathComponent("004.jpg"))
        saveJPEG(renderNightPanelPage(
            size: size,
            pageNum: 5,
            topBubble: "すごい…\n星が動いてる",
            rightBubble: "忘れた物語が\nここに集まる",
            leftBubble: "明日も来るよ"
        ), to: dir.appendingPathComponent("005.jpg"))
        saveJPEG(renderNightEnding(size: size), to: dir.appendingPathComponent("006.jpg"))
    }

    private static func renderNightCover(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.18, green: 0.22, blue: 0.27, alpha: 1).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }

            // Moon halo
            UIColor(red: 0.96, green: 0.91, blue: 0.78, alpha: 0.92).setFill()
            cg.fillEllipse(in: CGRect(x: 680, y: 200, width: 320, height: 320))
            UIColor(red: 0.12, green: 0.15, blue: 0.19, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 750, y: 170, width: 290, height: 290))

            // Silhouette bookshelves
            UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 0.9).setFill()
            cg.fill(CGRect(x: 0, y: 1120, width: size.width, height: 580))
            for i in 0..<12 {
                let bx = CGFloat(i) * 96 + 24
                let bh = CGFloat(240 + (i * 53) % 180)
                UIColor(white: 0.92, alpha: 0.10).setFill()
                cg.fill(CGRect(x: bx, y: 1120 - bh, width: 72, height: bh + 20))
            }

            // Accent vermilion seal
            UIColor(red: 0.79, green: 0.33, blue: 0.24, alpha: 1).setFill()
            let sealRect = CGRect(x: 110, y: 190, width: 140, height: 320)
            UIBezierPath(roundedRect: sealRect, cornerRadius: 18).fill()

            let volAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 42, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            "VOL\n01".draw(in: sealRect.insetBy(dx: 24, dy: 82), withAttributes: volAttrs)

            // Main Japanese/Chinese title
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 132, weight: .heavy),
                .foregroundColor: UIColor(red: 0.97, green: 0.94, blue: 0.88, alpha: 1)
            ]
            "夜行书屋".draw(at: CGPoint(x: 120, y: 1220), withAttributes: titleAttrs)

            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 40, weight: .medium),
                .foregroundColor: UIColor(red: 0.85, green: 0.78, blue: 0.66, alpha: 0.9)
            ]
            "漫糯 Manul · 分镜导读 & 生肉翻译演示样刊".draw(at: CGPoint(x: 128, y: 1410), withAttributes: subAttrs)
        }
    }

    private static func renderNightPanelPage(
        size: CGSize,
        pageNum: Int,
        topBubble: String,
        rightBubble: String,
        leftBubble: String
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            let topPanel = CGRect(x: 68, y: 76, width: size.width - 136, height: 610)
            let rightBottom = CGRect(x: 626, y: 762, width: 506, height: 820)
            let leftBottom = CGRect(x: 68, y: 762, width: 492, height: 820)

            drawInkPanel(cg: cg, rect: topPanel, tone: 0.90) {
                // Stylized window & speed lines
                cg.setStrokeColor(UIColor(white: 0.25, alpha: 0.28).cgColor)
                cg.setLineWidth(3)
                for i in stride(from: 0, to: 1100, by: 46) {
                    cg.move(to: CGPoint(x: topPanel.minX + CGFloat(i), y: topPanel.minY))
                    cg.addLine(to: CGPoint(x: topPanel.midX, y: topPanel.maxY + 80))
                }
                cg.strokePath()
                drawJapaneseBubble(rect: CGRect(x: 780, y: 130, width: 280, height: 340), text: topBubble)
            }

            drawInkPanel(cg: cg, rect: rightBottom, tone: 0.85) {
                drawCharacterSilhouette(cg: cg, center: CGPoint(x: rightBottom.midX, y: rightBottom.maxY - 210), scale: 1.0)
                drawJapaneseBubble(rect: CGRect(x: 820, y: 812, width: 260, height: 330), text: rightBubble)
            }

            drawInkPanel(cg: cg, rect: leftBottom, tone: 0.94) {
                // Floating glowing book
                let bookRect = CGRect(x: leftBottom.midX - 110, y: leftBottom.midY + 60, width: 220, height: 150)
                UIColor(white: 0.16, alpha: 1).setFill()
                UIBezierPath(roundedRect: bookRect, cornerRadius: 12).fill()
                UIColor.white.setFill()
                cg.fill(bookRect.insetBy(dx: 18, dy: 14))
                drawJapaneseBubble(rect: CGRect(x: 120, y: 822, width: 255, height: 300), text: leftBubble)
            }

            let numAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 28, weight: .medium),
                .foregroundColor: UIColor(white: 0.45, alpha: 1)
            ]
            "- \(pageNum) -".draw(at: CGPoint(x: size.width / 2 - 34, y: 1618), withAttributes: numAttrs)
        }
    }

    private static func renderWideSpread(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // Dramatic radial starlight
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.16).cgColor)
            cg.setLineWidth(4)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for angle in stride(from: 0.0, to: Double.pi * 2, by: 0.12) {
                cg.move(to: CGPoint(x: center.x + CGFloat(cos(angle)) * 260, y: center.y + CGFloat(sin(angle)) * 260))
                cg.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * 1400, y: center.y + CGFloat(sin(angle)) * 1400))
            }
            cg.strokePath()

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 96, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            "跨页大图 · 自动识别演示".draw(at: CGPoint(x: 680, y: 740), withAttributes: titleAttrs)

            drawJapaneseBubble(rect: CGRect(x: 1860, y: 200, width: 320, height: 390), text: "ここが\n星の書庫だ")
            drawJapaneseBubble(rect: CGRect(x: 240, y: 980, width: 320, height: 360), text: "全部のページが\n輝いている！")
        }
    }

    private static func renderNightEnding(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            let panel = CGRect(x: 90, y: 140, width: size.width - 180, height: 1400)
            drawInkPanel(cg: cg, rect: panel, tone: 0.96) {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 78, weight: .bold),
                    .foregroundColor: UIColor(white: 0.14, alpha: 1)
                ]
                "第一话 · 完".draw(at: CGPoint(x: 360, y: 700), withAttributes: attrs)
                drawJapaneseBubble(rect: CGRect(x: 740, y: 240, width: 280, height: 320), text: "つづく…\nまた来週！")
            }
        }
    }

    // MARK: - Book 2: Vintage Star Sea (Yellowed Noisy Scan + English Bubbles)

    private static func generateVintageStarSea(in dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = CGSize(width: 1100, height: 1580)

        saveJPEG(renderVintagePage(
            size: size,
            title: "STAR SEA\n1987",
            pageNum: 1,
            bubbleA: "VINTAGE ARCHIVE\nEDITION NO. 01",
            bubbleB: "TRY AI PAPER\nBLEACH NOW!",
            isCover: true
        ), to: dir.appendingPathComponent("001.jpg"), quality: 0.72)

        let dialogues: [(String, String)] = [
            ("HOLD ON! LOOK\nAT THE HORIZON!", "THAT SIGNAL IS\nFROM 1987!"),
            ("THE OLD SCAN\nIS SO YELLOW.", "TURN ON AI\nDENOISE MODE!"),
            ("CAN YOU READ\nTHOSE DETAILS?", "SHARP INK LINES\nARE BACK AGAIN."),
            ("SLIDE THE SPLIT\nBAR TO COMPARE.", "LEFT IS RAW,\nRIGHT IS CLEAN."),
            ("END OF ISSUE 1\nSTAR SEA ARCHIVE", "SEE YOU IN\nTHE NEXT ORBIT!")
        ]
        for (idx, pair) in dialogues.enumerated() {
            saveJPEG(renderVintagePage(
                size: size,
                title: nil,
                pageNum: idx + 2,
                bubbleA: pair.0,
                bubbleB: pair.1,
                isCover: false
            ), to: dir.appendingPathComponent(String(format: "%03d.jpg", idx + 2)), quality: 0.70)
        }
    }

    private static func renderVintagePage(
        size: CGSize,
        title: String?,
        pageNum: Int,
        bubbleA: String,
        bubbleB: String,
        isCover: Bool
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            // Intentionally yellowed aged paper base for demonstrating AI Bleach + Denoise
            UIColor(red: 0.89, green: 0.84, blue: 0.70, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // Foxing spots & aged vignette
            for i in 0..<180 {
                let x = CGFloat((i * 193) % Int(size.width))
                let y = CGFloat((i * 317) % Int(size.height))
                let r = CGFloat(1.5 + Double(i % 5) * 0.9)
                UIColor(red: 0.56, green: 0.45, blue: 0.30, alpha: CGFloat(0.10 + Double(i % 4) * 0.05)).setFill()
                cg.fillEllipse(in: CGRect(x: x, y: y, width: r, height: r))
            }

            if isCover, let title {
                let box = CGRect(x: 90, y: 120, width: size.width - 180, height: 1320)
                UIColor(red: 0.25, green: 0.20, blue: 0.16, alpha: 1).setStroke()
                let border = UIBezierPath(rect: box)
                border.lineWidth = 10
                border.stroke()

                UIColor(red: 0.72, green: 0.42, blue: 0.19, alpha: 0.85).setFill()
                cg.fillEllipse(in: CGRect(x: 280, y: 520, width: 540, height: 540))

                let tAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 120, weight: .black),
                    .foregroundColor: UIColor(red: 0.20, green: 0.16, blue: 0.12, alpha: 1)
                ]
                title.draw(at: CGPoint(x: 150, y: 210), withAttributes: tAttrs)

                drawEnglishBubble(rect: CGRect(x: 140, y: 1120, width: 420, height: 180), text: bubbleA, tintedYellow: true)
                drawEnglishBubble(rect: CGRect(x: 560, y: 1200, width: 390, height: 170), text: bubbleB, tintedYellow: true)
            } else {
                let top = CGRect(x: 72, y: 80, width: size.width - 144, height: 640)
                let bottom = CGRect(x: 72, y: 790, width: size.width - 144, height: 680)
                for p in [top, bottom] {
                    UIColor(red: 0.84, green: 0.79, blue: 0.66, alpha: 1).setFill()
                    cg.fill(p)
                    UIColor(red: 0.27, green: 0.22, blue: 0.18, alpha: 0.92).setStroke()
                    let path = UIBezierPath(rect: p)
                    path.lineWidth = 7
                    path.stroke()
                }
                // Cross-hatch halftone sketch inside panels
                cg.setStrokeColor(UIColor(red: 0.32, green: 0.26, blue: 0.20, alpha: 0.22).cgColor)
                cg.setLineWidth(2)
                for x in stride(from: top.minX, to: top.maxX, by: 22) {
                    cg.move(to: CGPoint(x: x, y: top.midY))
                    cg.addLine(to: CGPoint(x: x - 90, y: top.maxY))
                }
                cg.strokePath()

                // Planet ring illustration
                UIColor(red: 0.32, green: 0.25, blue: 0.19, alpha: 0.8).setStroke()
                let planet = UIBezierPath(ovalIn: CGRect(x: 340, y: 950, width: 380, height: 380))
                planet.lineWidth = 8
                planet.stroke()
                let ring = UIBezierPath(ovalIn: CGRect(x: 200, y: 1090, width: 660, height: 110))
                ring.lineWidth = 6
                ring.stroke()

                drawEnglishBubble(rect: CGRect(x: 130, y: 140, width: 420, height: 185), text: bubbleA, tintedYellow: true)
                drawEnglishBubble(rect: CGRect(x: 540, y: 840, width: 420, height: 185), text: bubbleB, tintedYellow: true)

                let nAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 26, weight: .regular),
                    .foregroundColor: UIColor(red: 0.35, green: 0.29, blue: 0.22, alpha: 1)
                ]
                "PAGE \(pageNum)".draw(at: CGPoint(x: 495, y: 1502), withAttributes: nAttrs)
            }
        }
    }

    // MARK: - Drawing Primitives

    private static func drawInkPanel(cg: CGContext, rect: CGRect, tone: CGFloat, content: () -> Void) {
        cg.saveGState()
        UIColor(white: tone, alpha: 1).setFill()
        cg.fill(rect)
        cg.clip(to: rect)
        content()
        cg.restoreGState()

        UIColor(white: 0.10, alpha: 1).setStroke()
        let border = UIBezierPath(rect: rect)
        border.lineWidth = 8
        border.stroke()
    }

    private static func drawCharacterSilhouette(cg: CGContext, center: CGPoint, scale: CGFloat) {
        UIColor(white: 0.18, alpha: 0.92).setFill()
        cg.fillEllipse(in: CGRect(x: center.x - 85 * scale, y: center.y - 160 * scale, width: 170 * scale, height: 185 * scale))
        let shoulders = UIBezierPath()
        shoulders.move(to: CGPoint(x: center.x - 165 * scale, y: center.y + 220 * scale))
        shoulders.addQuadCurve(
            to: CGPoint(x: center.x + 165 * scale, y: center.y + 220 * scale),
            controlPoint: CGPoint(x: center.x, y: center.y - 35 * scale)
        )
        shoulders.close()
        shoulders.fill()
    }

    private static func drawJapaneseBubble(rect: CGRect, text: String) {
        let bubble = UIBezierPath(ovalIn: rect)
        UIColor.white.setFill()
        bubble.fill()
        UIColor(white: 0.10, alpha: 1).setStroke()
        bubble.lineWidth = 5
        bubble.stroke()

        // Vertical Japanese columns right-to-left
        let columns = text.components(separatedBy: "\n")
        let fontSize: CGFloat = 34
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor(white: 0.10, alpha: 1)
        ]

        let colSpacing: CGFloat = 46
        let totalW = CGFloat(columns.count) * colSpacing
        var x = rect.midX + totalW / 2 - colSpacing + 6
        for col in columns {
            var y = rect.midY - CGFloat(col.count) * 19
            for ch in col {
                String(ch).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
                y += 38
            }
            x -= colSpacing
        }
    }

    private static func drawEnglishBubble(rect: CGRect, text: String, tintedYellow: Bool) {
        let bubble = UIBezierPath(roundedRect: rect, cornerRadius: rect.height * 0.42)
        let bg = tintedYellow
            ? UIColor(red: 0.93, green: 0.89, blue: 0.77, alpha: 1)
            : UIColor.white
        bg.setFill()
        bubble.fill()
        UIColor(red: 0.24, green: 0.19, blue: 0.15, alpha: 1).setStroke()
        bubble.lineWidth = 5
        bubble.stroke()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineSpacing = 6
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 33, weight: .heavy),
            .foregroundColor: UIColor(red: 0.22, green: 0.17, blue: 0.14, alpha: 1),
            .paragraphStyle: para
        ]
        let inset = rect.insetBy(dx: 24, dy: 44)
        text.draw(in: inset, withAttributes: attrs)
    }

    private static func saveJPEG(_ image: UIImage, to url: URL, quality: CGFloat = 0.88) {
        if let data = image.jpegData(compressionQuality: quality) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
