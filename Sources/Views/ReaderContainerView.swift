import SwiftUI
import UIKit

struct ReaderContainerView: View {
    @EnvironmentObject private var store: BookshelfStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    let context: ActiveReadingContext

    @State private var currentChapter: MangaChapter
    @State private var session: ChapterPageSession?
    @State private var totalPages: Int = 0
    @State private var currentPageIndex: Int = 0
    @State private var direction: ReadingDirection = .rightToLeft
    @State private var dualPageEnabled: Bool = true
    @State private var firstPageSingleOffset: Bool = true

    @State private var primaryRawImage: UIImage?
    @State private var primaryDisplayImage: UIImage?
    @State private var secondaryDisplayImage: UIImage?
    @State private var loadID = UUID()
    @State private var webtoonErrors: [Int: String] = [:]
    @State private var webtoonImages: [Int: UIImage] = [:]

    @State private var isLoadingPage = true
    @State private var loadingStatusText = "正在连接数据源..."
    @State private var loadError: String?
    @State private var showHUD = true

    // AI 1: Image Restoration + Before/After Split Comparison
    @State private var enhancePreset: MangaEnhancePreset = .off
    @State private var isComparingSplit = false
    @State private var splitRatio: CGFloat = 0.50

    // AI 2: Guided Panel-by-Panel Mode
    @State private var isGuidedPanelMode = false
    @State private var detectedPanels: [PanelRect] = []
    @State private var currentPanelIndex: Int = 0

    // AI 3: In-Place Speech Bubble Translation
    @State private var isTranslationActive = false
    @State private var isTranslating = false
    @State private var bubblesByPage: [Int: [BubbleOverlay]] = [:]
    @State private var aiStatusMessage: String?
    @StateObject private var systemTranslationCoordinator = SystemTranslationCoordinator()

    init(context: ActiveReadingContext) {
        self.context = context
        self._currentChapter = State(initialValue: context.chapter)
    }

    private var liveChapters: [MangaChapter] {
        store.books.first(where: { $0.id == context.book.id })?.chapters ?? context.book.chapters
    }

    private var currentChapterIndex: Int? {
        liveChapters.firstIndex(where: { $0.id == currentChapter.id })
    }

    private var hasPrevChapter: Bool {
        guard let idx = currentChapterIndex else { return false }
        return idx > 0
    }

    private var hasNextChapter: Bool {
        guard let idx = currentChapterIndex else { return false }
        return idx + 1 < liveChapters.count
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            contentCanvas

            // Lazy-mount iOS 18+ Translation host view only when offline translation is actively toggled on
            #if canImport(Translation)
            if #available(iOS 18.0, *), isTranslationActive && store.settings.translationEngine == .systemOffline {
                SystemTranslationHostView(coordinator: systemTranslationCoordinator)
            }
            #endif

            if isLoadingPage && primaryDisplayImage == nil && direction != .verticalWebtoon {
                VStack(spacing: 12) {
                    ProgressView().tint(.white).scaleEffect(1.2)
                    Text(loadingStatusText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
            }

            if isLoadingPage && primaryDisplayImage != nil && direction.isHorizontalPaged {
                HStack {
                    ProgressView().tint(.white)
                    Text(loadingStatusText).font(.caption).foregroundStyle(.white)
                }
                .padding(12)
                .background(.black.opacity(0.72), in: Capsule())
                .allowsHitTesting(false)
            }

            if let loadError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(loadError)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    HStack(spacing: 14) {
                        Button("重试") {
                            Task {
                                if totalPages == 0, let s = session {
                                    await initializeSession(s)
                                } else {
                                    await loadCurrentSpread()
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("返回") { dismiss() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }

            if let msg = aiStatusMessage {
                VStack {
                    Text(msg)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.75), in: Capsule())
                        .padding(.top, showHUD ? 68 : 20)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            if isComparingSplit && enhancePreset != .off && direction != .verticalWebtoon {
                splitComparisonSliderOverlay
            }

            if showHUD {
                hudOverlay
            }
        }
        .statusBarHidden(!showHUD)
        .onAppear {
            direction = context.book.preferredDirection
            dualPageEnabled = store.settings.dualPageInLandscape
            firstPageSingleOffset = store.settings.firstPageSingleOffset
            enhancePreset = store.settings.enhancePreset
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
            openChapter(currentChapter, startAtLastPage: false)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: enhancePreset) { _, _ in
            if enhancePreset == .off { isComparingSplit = false }
            Task { await loadCurrentSpread() }
        }
        .onChange(of: dualPageEnabled) { _, _ in
            Task { await loadCurrentSpread() }
        }
        .onChange(of: firstPageSingleOffset) { _, _ in
            Task { await loadCurrentSpread() }
        }
        .onChange(of: direction) { _, newDir in
            store.updateBookDirection(bookID: context.book.id, direction: newDir)
            if newDir == .verticalWebtoon {
                isGuidedPanelMode = false
                isComparingSplit = false
            }
            Task { await loadCurrentSpread() }
        }
    }

    // MARK: - Main Canvas

    @ViewBuilder
    private var contentCanvas: some View {
        if direction == .verticalWebtoon {
            webtoonScrollView
        } else if let display = primaryDisplayImage {
            ZoomablePageCanvas(
                primaryImage: display,
                secondaryImage: (isGuidedPanelMode || isComparingSplit || isTranslationActive) ? nil : secondaryDisplayImage,
                direction: direction,
                comparisonOriginalImage: (isComparingSplit && enhancePreset != .off) ? primaryRawImage : nil,
                comparisonSplitRatio: splitRatio,
                activePanelRect: activePanelNormalizedRect,
                bubbles: isTranslationActive ? (bubblesByPage[currentPageIndex] ?? []) : [],
                onToggleBubbleOriginal: { bubbleID in
                    toggleBubbleOriginal(page: currentPageIndex, bubbleID: bubbleID)
                },
                onTapLeft: { handleEdgeTap(isLeft: true) },
                onTapCenter: {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showHUD.toggle()
                    }
                },
                onTapRight: { handleEdgeTap(isLeft: false) },
                onPageTurn: { turnPage(forward: $0) }
            )
            .ignoresSafeArea()
        } else {
            Color.black.ignoresSafeArea()
        }
    }

    private var webtoonScrollView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<max(0, totalPages), id: \.self) { idx in
                    Group {
                        if let img = webtoonImages[idx] {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                        } else if let error = webtoonErrors[idx] {
                            Button("第 \(idx + 1) 页加载失败 · \(error) · 点此重试") {
                                webtoonErrors[idx] = nil
                            }.padding()
                        } else {
                            Rectangle()
                                .fill(Color(white: 0.12))
                                .aspectRatio(0.7, contentMode: .fit)
                                .overlay {
                                    ProgressView().tint(.white.opacity(0.6))
                                }
                                .task {
                                    await loadWebtoonPage(idx)
                                }
                        }
                    }
                    .onDisappear { webtoonImages.removeValue(forKey: idx) }
                    .onAppear {
                        currentPageIndex = idx
                        store.updateProgress(
                            bookID: context.book.id,
                            chapterID: currentChapter.id,
                            pageIndex: idx,
                            totalPages: totalPages
                        )
                    }
                }
            }
        }
        .ignoresSafeArea()
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                showHUD.toggle()
            }
        }
    }

    private var activePanelNormalizedRect: CGRect? {
        guard isGuidedPanelMode,
              !detectedPanels.isEmpty,
              currentPanelIndex >= 0,
              currentPanelIndex < detectedPanels.count else {
            return nil
        }
        return detectedPanels[currentPanelIndex].cgRect
    }

    // MARK: - Split Comparison Slider Overlay

    private var splitComparisonSliderOverlay: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                Text("原图")
                    .font(.caption2.bold())
                    .foregroundStyle(.white.opacity(0.85))
                Slider(value: $splitRatio, in: 0.05...0.95)
                    .tint(Color(hex: "#C9553E"))
                Text(enhancePreset.shortName)
                    .font(.caption2.bold())
                    .foregroundStyle(Color(hex: "#F2A65A"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.black.opacity(0.72), in: Capsule())
            .padding(.horizontal, 28)
            .padding(.bottom, showHUD ? 156 : 36)
        }
    }

    // MARK: - Immersive HUD

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.headline)
                        .padding(10)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(context.book.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(currentChapter.title) · \(pageBadgeText)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer()

                if sizeClass == .regular && direction != .verticalWebtoon {
                    Menu {
                        Toggle("横屏双页拼合", isOn: $dualPageEnabled)
                        Toggle("首页单页偏移（对齐跨页）", isOn: $firstPageSingleOffset)
                    } label: {
                        Image(systemName: "book.pages")
                            .font(.body)
                            .padding(10)
                            .background(.black.opacity(0.55), in: Circle())
                            .foregroundStyle(dualPageEnabled ? Color(hex: "#E88D67") : .white)
                    }
                }

                Menu {
                    ForEach(ReadingDirection.allCases) { dir in
                        Button {
                            direction = dir
                        } label: {
                            Label(dir.displayName, systemImage: dir == direction ? "checkmark" : "")
                        }
                    }
                } label: {
                    Text(direction.shortLabel)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(
                LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
            )

            Spacer()

            // Bottom AI pill + optional Chapter switcher + Safe Page scrubber
            VStack(spacing: 10) {
                aiToolbarPill

                if direction.isHorizontalPaged && totalPages > 0 {
                    HStack(spacing: 8) {
                        Button("上一页") { turnPage(forward: false) }
                            .accessibilityIdentifier("reader.previous")
                        Spacer(minLength: 2)
                        Text(direction == .rightToLeft ? "右滑或上滑翻页" : "左滑或上滑翻页")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Spacer(minLength: 2)
                        Button("下一页") { turnPage(forward: true) }
                            .accessibilityIdentifier("reader.next")
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .padding(.horizontal, 18)
                }

                if liveChapters.count > 1 {
                    HStack(spacing: 16) {
                        Button {
                            switchChapter(offset: -1, startAtLastPage: false)
                        } label: {
                            Label("上一话", systemImage: "backward.end.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .disabled(!hasPrevChapter)
                        .foregroundStyle(hasPrevChapter ? .white : .white.opacity(0.35))

                        if let idx = currentChapterIndex {
                            Text("第 \(idx + 1) / \(liveChapters.count) 话")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }

                        Button {
                            switchChapter(offset: 1, startAtLastPage: false)
                        } label: {
                            Label("下一话", systemImage: "forward.end.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .disabled(!hasNextChapter)
                        .foregroundStyle(hasNextChapter ? .white : .white.opacity(0.35))
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 12) {
                    Text("\(totalPages > 0 ? currentPageIndex + 1 : 0)")
                        .accessibilityIdentifier("reader.page")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 34)

                    // Guard against SwiftUI Slider crash when range is `0...0` with `step: 1`
                    if totalPages > 1 {
                        let maxPage = Double(totalPages - 1)
                        Slider(
                            value: Binding(
                                get: { min(maxPage, max(0, Double(currentPageIndex))) },
                                set: { currentPageIndex = min(totalPages - 1, max(0, Int($0.rounded()))) }
                            ),
                            in: 0...maxPage,
                            step: 1,
                            onEditingChanged: { editing in
                                if !editing {
                                    currentPanelIndex = 0
                                    Task { await loadCurrentSpread() }
                                }
                            }
                        )
                        .tint(Color(hex: "#C9553E"))
                    } else {
                        Capsule()
                            .fill(Color.white.opacity(0.25))
                            .frame(height: 4)
                            .frame(maxWidth: .infinity)
                    }

                    Text("\(totalPages)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 34)
                }
                .padding(.horizontal, 18)
            }
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
            )
        }
        .transition(.opacity)
    }

    private var aiToolbarPill: some View {
        HStack(spacing: 8) {
            // AI 1: Image Restoration menu
            Menu {
                ForEach(MangaEnhancePreset.allCases) { preset in
                    Button {
                        enhancePreset = preset
                        store.settings.enhancePreset = preset
                        store.saveSettings()
                        showTransientStatus("画质修复：\(preset.displayName)")
                    } label: {
                        Label(preset.displayName, systemImage: preset == enhancePreset ? "checkmark" : "sparkles")
                    }
                }
                if enhancePreset != .off {
                    Divider()
                    Toggle("原图/修复后 分屏对比", isOn: $isComparingSplit)
                }
            } label: {
                aiChip(
                    icon: "wand.and.stars",
                    label: enhancePreset == .off ? "AI 修复" : enhancePreset.shortName,
                    active: enhancePreset != .off
                )
            }

            if enhancePreset != .off && direction != .verticalWebtoon {
                Button {
                    withAnimation { isComparingSplit.toggle() }
                } label: {
                    aiChip(icon: "rectangle.split.2x1", label: "对比", active: isComparingSplit)
                }
            }

            // AI 2: Guided Panel Mode
            if direction != .verticalWebtoon {
                Button {
                    Task { await toggleGuidedPanelMode() }
                } label: {
                    aiChip(
                        icon: "viewfinder",
                        label: isGuidedPanelMode && !detectedPanels.isEmpty
                            ? "分镜 \(currentPanelIndex + 1)/\(detectedPanels.count)"
                            : "分镜导读",
                        active: isGuidedPanelMode
                    )
                }
            }

            // AI 3: In-Place Speech Bubble Translation
            if direction != .verticalWebtoon {
                Button {
                    Task { await toggleBubbleTranslation() }
                } label: {
                    HStack(spacing: 4) {
                        if isTranslating {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "captions.bubble")
                                .font(.caption)
                        }
                        Text(isTranslating ? "识别中" : (isTranslationActive ? "已译" : "气泡翻译"))
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(isTranslationActive ? Color(hex: "#C9553E") : Color.white.opacity(0.14), in: Capsule())
                    .foregroundStyle(.white)
                }
                .disabled(isTranslating)
            }
        }
        .padding(.horizontal, 12)
    }

    private func aiChip(icon: String, label: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
            Text(label)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(active ? Color(hex: "#C9553E") : Color.white.opacity(0.14), in: Capsule())
        .foregroundStyle(.white)
    }

    private var pageBadgeText: String {
        if isGuidedPanelMode && !detectedPanels.isEmpty {
            return "P\(currentPageIndex + 1)/\(max(1, totalPages)) · 分镜 \(currentPanelIndex + 1)/\(detectedPanels.count)"
        }
        if secondaryDisplayImage != nil {
            return "P\(currentPageIndex + 1)-\(currentPageIndex + 2)/\(max(1, totalPages))"
        }
        return totalPages > 0 ? "P\(currentPageIndex + 1)/\(totalPages)" : "准备中..."
    }

    // MARK: - Chapter & Session Management

    private func openChapter(_ chapter: MangaChapter, startAtLastPage: Bool) {
        currentChapter = chapter
        primaryRawImage = nil
        primaryDisplayImage = nil
        secondaryDisplayImage = nil
        loadID = UUID()
        webtoonErrors = [:]
        webtoonImages = [:]
        bubblesByPage = [:]
        detectedPanels = []
        currentPanelIndex = 0
        totalPages = 0
        currentPageIndex = startAtLastPage ? 0 : max(0, chapter.lastReadPage)
        loadingStatusText = "正在连接「\(chapter.title)」..."

        let src = store.source(for: chapter.sourceID ?? context.book.sourceID) ?? context.source
        let s = ChapterPageSession(chapter: chapter, source: src)
        self.session = s
        Task { await initializeSession(s, jumpToEnd: startAtLastPage) }
    }

    private func switchChapter(offset: Int, startAtLastPage: Bool) {
        guard let idx = currentChapterIndex else { return }
        let targetIdx = idx + offset
        guard targetIdx >= 0 && targetIdx < liveChapters.count else { return }
        let nextChapter = liveChapters[targetIdx]
        showTransientStatus("切换至：\(nextChapter.title)")
        openChapter(nextChapter, startAtLastPage: startAtLastPage)
    }

    private func initializeSession(_ s: ChapterPageSession, jumpToEnd: Bool = false) async {
        isLoadingPage = true
        loadError = nil
        do {
            let count = try await s.prepare { msg in
                await MainActor.run {
                    self.loadingStatusText = msg
                }
            }
            guard session === s else { return }
            guard count > 0 else { throw ProviderError.parsingFailed("没有可读页面") }
            totalPages = count
            if jumpToEnd {
                currentPageIndex = max(0, count - 1)
            } else {
                currentPageIndex = min(max(0, currentPageIndex), max(0, count - 1))
            }
            await loadCurrentSpread()
        } catch {
            guard session === s else { return }
            loadError = error.localizedDescription
            isLoadingPage = false
        }
    }

    private func shouldPairDualPage(for pageIndex: Int, primary: UIImage) -> Bool {
        guard dualPageEnabled, sizeClass == .regular, direction.isHorizontalPaged else {
            return false
        }
        if firstPageSingleOffset && pageIndex == 0 {
            return false
        }
        if primary.size.width > primary.size.height * 1.05 {
            return false
        }
        return (pageIndex + 1) < totalPages
    }

    private func loadCurrentSpread() async {
        guard let session, totalPages > 0 else { return }
        isLoadingPage = true
        loadError = nil
        loadingStatusText = "正在加载第 \(currentPageIndex + 1) 页..."
        let id = UUID()
        loadID = id
        let page = currentPageIndex
        defer { if id == loadID { isLoadingPage = false } }

        do {
            let rawPrimary = try await session.loadPage(at: page)
            let enhancedPrimary = await MangaEnhancerEngine.shared.enhance(
                image: rawPrimary,
                preset: enhancePreset,
                cacheKeyPrefix: "\(currentChapter.id.uuidString)_p\(page)"
            )
            guard id == loadID, page == currentPageIndex else { return }
            primaryRawImage = rawPrimary
            primaryDisplayImage = enhancedPrimary

            secondaryDisplayImage = nil
            if !isGuidedPanelMode && !isComparingSplit && !isTranslationActive && shouldPairDualPage(for: page, primary: rawPrimary) {
                let rawSecond = try await session.loadPage(at: page + 1)
                guard id == loadID, page == currentPageIndex else { return }
                if rawSecond.size.width > rawSecond.size.height * 1.05 {
                    secondaryDisplayImage = nil
                } else {
                    let enhancedSecond = await MangaEnhancerEngine.shared.enhance(
                        image: rawSecond,
                        preset: enhancePreset,
                        cacheKeyPrefix: "\(currentChapter.id.uuidString)_p\(page + 1)"
                    )
                    guard id == loadID, page == currentPageIndex else { return }
                    secondaryDisplayImage = enhancedSecond
                }
            } else {
                secondaryDisplayImage = nil
            }

            store.updateProgress(
                bookID: context.book.id,
                chapterID: currentChapter.id,
                pageIndex: page,
                totalPages: totalPages,
                coverImage: page == 0 ? rawPrimary : nil
            )

            await session.prefetch(around: page, ahead: store.settings.prefetchPagesAhead)

            if isGuidedPanelMode {
                await detectPanelsForCurrentPage(rawPrimary)
            }
            if isTranslationActive && bubblesByPage[page] == nil {
                await translateCurrentPage(rawPrimary)
            }
        } catch {
            guard id == loadID, page == currentPageIndex else { return }
            loadError = error.localizedDescription
        }
    }

    private func loadWebtoonPage(_ idx: Int) async {
        guard let session else { return }
        do {
            let raw = try await session.loadPage(at: idx)
            let out = await MangaEnhancerEngine.shared.enhance(
                image: raw,
                preset: enhancePreset,
                cacheKeyPrefix: "\(currentChapter.id.uuidString)_p\(idx)"
            )
            guard !Task.isCancelled, self.session === session else { return }
            webtoonImages[idx] = out
        } catch {
            if !Task.isCancelled && self.session === session { webtoonErrors[idx] = error.localizedDescription }
        }
    }

    private func handleEdgeTap(isLeft: Bool) {
        let forward = (direction == .rightToLeft) ? isLeft : !isLeft
        turnPage(forward: store.settings.tapZoneReversed ? !forward : forward)
    }

    private func turnPage(forward effectiveForward: Bool) {
        guard totalPages > 0, direction.isHorizontalPaged else { return }

        if isGuidedPanelMode && !detectedPanels.isEmpty {
            if effectiveForward {
                if currentPanelIndex + 1 < detectedPanels.count {
                    currentPanelIndex += 1
                } else {
                    stepPage(delta: 1, jumpToLastPanel: false)
                }
            } else {
                if currentPanelIndex > 0 {
                    currentPanelIndex -= 1
                } else {
                    stepPage(delta: -1, jumpToLastPanel: true)
                }
            }
            return
        }

        let step = secondaryDisplayImage == nil ? 1 : 2
        let back = currentPageIndex == 1 ? 1 : step
        stepPage(delta: effectiveForward ? step : -back, jumpToLastPanel: false)
    }

    private func stepPage(delta: Int, jumpToLastPanel: Bool) {
        guard totalPages > 0 else { return }
        let rawNext = currentPageIndex + delta
        if rawNext >= totalPages {
            if hasNextChapter {
                switchChapter(offset: 1, startAtLastPage: false)
            } else {
                showTransientStatus(totalPages == 1 ? "当前文件只识别到 1 页" : "已经是最后一页")
            }
            return
        }
        if rawNext < 0 {
            if hasPrevChapter {
                switchChapter(offset: -1, startAtLastPage: true)
            } else {
                showTransientStatus(direction == .rightToLeft ? "已在首页，向右或向上滑动看下一页" : "已在首页，向左或向上滑动看下一页")
            }
            return
        }
        currentPageIndex = rawNext
        currentPanelIndex = jumpToLastPanel ? Int.max : 0
        Task { await loadCurrentSpread() }
    }

    // MARK: - AI 2: Guided Panel Mode

    private func toggleGuidedPanelMode() async {
        isGuidedPanelMode.toggle()
        if isGuidedPanelMode {
            isComparingSplit = false
            if let raw = primaryRawImage {
                await detectPanelsForCurrentPage(raw)
                showTransientStatus("分镜导读已开启（检测到 \(detectedPanels.count) 格）")
            }
        } else {
            detectedPanels = []
            currentPanelIndex = 0
            await loadCurrentSpread()
        }
    }

    private func detectPanelsForCurrentPage(_ image: UIImage) async {
        let panels = await MangaPanelDetector.detectPanels(in: image, direction: direction)
        detectedPanels = panels
        if currentPanelIndex == Int.max {
            currentPanelIndex = max(0, panels.count - 1)
        } else {
            currentPanelIndex = min(currentPanelIndex, max(0, panels.count - 1))
        }
    }

    // MARK: - AI 3: Speech Bubble Translation

    private func toggleBubbleTranslation() async {
        if isTranslationActive {
            isTranslationActive = false
            showTransientStatus("已隐藏原位翻译")
            return
        }
        isTranslationActive = true
        if bubblesByPage[currentPageIndex] != nil {
            showTransientStatus("已显示译文（轻点气泡可切换原文）")
            return
        }
        if let raw = primaryRawImage {
            await translateCurrentPage(raw)
        }
    }

    private func translateCurrentPage(_ image: UIImage) async {
        let pageIdx = currentPageIndex
        isTranslating = true
        defer { isTranslating = false }

        do {
            let candidates = try await MangaBubbleTranslator.extractBubbles(
                from: image,
                language: store.settings.sourceLanguage
            )
            guard !candidates.isEmpty else {
                bubblesByPage[pageIdx] = []
                showTransientStatus("本页未识别到对白气泡")
                return
            }

            let overlays: [BubbleOverlay]
            if store.settings.translationEngine == .cloudLLM {
                overlays = try await MangaBubbleTranslator.translateViaCloudLLM(
                    candidates: candidates,
                    sourceLanguage: store.settings.sourceLanguage,
                    targetLanguageCode: store.settings.targetLanguageCode,
                    baseURL: store.settings.aiTranslateBaseURL,
                    model: store.settings.aiTranslateModel,
                    apiKey: KeychainHelper.aiTranslateAPIKey()
                )
            } else {
                do {
                    overlays = try await systemTranslationCoordinator.translateBatch(
                        candidates: candidates,
                        sourceLanguageCode: store.settings.sourceLanguage.rawValue,
                        targetLanguageCode: store.settings.targetLanguageCode
                    )
                } catch {
                    let llmKey = KeychainHelper.aiTranslateAPIKey()
                    if !llmKey.isEmpty {
                        overlays = try await MangaBubbleTranslator.translateViaCloudLLM(
                            candidates: candidates,
                            sourceLanguage: store.settings.sourceLanguage,
                            targetLanguageCode: store.settings.targetLanguageCode,
                            baseURL: store.settings.aiTranslateBaseURL,
                            model: store.settings.aiTranslateModel,
                            apiKey: llmKey
                        )
                    } else {
                        throw error
                    }
                }
            }

            bubblesByPage[pageIdx] = overlays
            showTransientStatus("已原位翻译 \(overlays.count) 处气泡（轻点气泡看原文）")
        } catch {
            isTranslationActive = false
            showTransientStatus("翻译失败：\(error.localizedDescription)")
        }
    }

    private func toggleBubbleOriginal(page: Int, bubbleID: String) {
        guard var list = bubblesByPage[page],
              let idx = list.firstIndex(where: { $0.id == bubbleID }) else { return }
        list[idx].showOriginal.toggle()
        bubblesByPage[page] = list
    }

    private func showTransientStatus(_ text: String) {
        withAnimation { aiStatusMessage = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if aiStatusMessage == text {
                withAnimation { aiStatusMessage = nil }
            }
        }
    }
}
