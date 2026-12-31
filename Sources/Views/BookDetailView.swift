import SwiftUI
import UIKit

struct BookDetailView: View {
    @EnvironmentObject private var store: BookshelfStore
    let bookID: UUID

    private var book: MangaBook? {
        store.books.first { $0.id == bookID }
    }

    private var palette: ManulPalette {
        ManulPalette.palette(for: store.settings.appearance)
    }

    var body: some View {
        Group {
            if let book {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        headerSection(book)
                        directionPicker(book)
                        chapterListSection(book)
                    }
                    .padding(20)
                }
                .background(palette.background.ignoresSafeArea())
                .navigationTitle(book.title)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ContentUnavailableView("书籍已移除", systemImage: "book.closed")
            }
        }
    }

    private func headerSection(_ book: MangaBook) -> some View {
        HStack(alignment: .top, spacing: 20) {
            BookSpineCardView(book: book, palette: palette, showAsSpineView: true)
                .frame(width: 138)

            VStack(alignment: .leading, spacing: 10) {
                Text(book.title)
                    .font(.title2.bold())
                    .foregroundStyle(palette.primaryText)

                if !book.author.isEmpty {
                    Label(book.author, systemImage: book.sourceType.systemImage)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                }

                HStack(spacing: 6) {
                    badge(book.format.label)
                    badge("\(book.effectiveTotalPages) 页")
                    if book.format.supportsRemoteRangeStreaming && book.sourceType != .local {
                        badge(book.format == .pdf ? "分段直读" : "免解压直读")
                    }
                }

                if !book.summary.isEmpty {
                    Text(book.summary)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(4)
                }

                Button {
                    store.openBook(book)
                } label: {
                    Label(
                        book.overallProgress > 0.01 ? "继续阅读 (\(Int(book.overallProgress * 100))%)" : "开始阅读",
                        systemImage: "book.pages.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .padding(.top, 4)
            }
        }
    }

    private func directionPicker(_ book: MangaBook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本书阅读方向")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)

            Picker("阅读方向", selection: Binding(
                get: { book.preferredDirection },
                set: { store.updateBookDirection(bookID: book.id, direction: $0) }
            )) {
                ForEach(ReadingDirection.allCases) { dir in
                    Text(dir.displayName).tag(dir)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(14)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func chapterListSection(_ book: MangaBook) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("章节 / 分卷（\(book.chapters.count)）")
                .font(.headline)
                .foregroundStyle(palette.primaryText)

            ForEach(book.chapters) { chapter in
                HStack(spacing: 12) {
                    Button {
                        store.openBook(book, chapter: chapter)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chapter.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            HStack(spacing: 8) {
                                Text(chapter.format.label)
                                if !chapter.formattedSize.isEmpty {
                                    Text(chapter.formattedSize)
                                }
                                if chapter.totalPages > 0 {
                                    Text("第 \(chapter.lastReadPage + 1)/\(chapter.totalPages) 页")
                                }
                                if chapter.isDownloadedOffline {
                                    Text("已离线")
                                        .foregroundStyle(.green)
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                    }
                    .buttonStyle(.plain)

                    if chapter.sourceType != .local && !chapter.isDownloadedOffline {
                        if let prog = store.offlineDownloadProgress[chapter.id] {
                            VStack(spacing: 2) {
                                ProgressView(value: Double(min(prog.done, max(1, prog.total))), total: Double(max(1, prog.total)))
                                    .frame(width: 56)
                                Text("\(prog.done)/\(prog.total)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                            }
                        } else {
                            Button {
                                Task {
                                    await store.downloadChapterOffline(bookID: book.id, chapterID: chapter.id)
                                }
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.title3)
                                    .foregroundStyle(palette.accent)
                            }
                        }
                    } else if chapter.isDownloadedOffline {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                .padding(14)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(palette.surface, in: Capsule())
            .foregroundStyle(palette.secondaryText)
            .overlay(Capsule().strokeBorder(palette.subtleBorder, lineWidth: 1))
    }
}
