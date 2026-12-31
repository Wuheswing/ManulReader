import SwiftUI

// Simulator-only entry point. The distributable app uses ManulReaderApp.
@main
struct FixtureApp: App {
    @StateObject private var store = BookshelfStore()
    private let reading: ActiveReadingContext

    init() {
        let source = MangaSource(name: "Fixture", type: .webdav, baseURL: "http://127.0.0.1:18934")
        let chapter = MangaChapter(title: "Three pages", format: .pdf, sourceType: .webdav,
                                   sourceID: source.id, remotePath: "/pages.pdf")
        let book = MangaBook(title: "Swipe", format: .pdf, sourceType: .webdav,
                             sourceID: source.id, preferredDirection: .rightToLeft, chapters: [chapter])
        reading = ActiveReadingContext(book: book, chapter: chapter, source: source)
    }

    var body: some Scene {
        WindowGroup {
            ReaderContainerView(context: reading).environmentObject(store)
        }
    }
}
