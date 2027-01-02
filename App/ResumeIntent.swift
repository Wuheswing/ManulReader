import AppIntents
import SwiftUI

// A cold launch may finish performing the intent before Home appears.
@MainActor final class ResumeRequest:ObservableObject {
    static let shared=ResumeRequest()
    @Published var pending=false
}

struct ResumeComicIntent:AppIntent {
    static var title:LocalizedStringResource="继续阅读"
    static var openAppWhenRun:Bool=true
    @MainActor func perform() async throws -> some IntentResult {
        ResumeRequest.shared.pending=true
        return .result()
    }
}

struct ComicShortcuts:AppShortcutsProvider {
    static var appShortcuts:[AppShortcut] {
        AppShortcut(intent:ResumeComicIntent(),phrases:["用\(.applicationName)继续阅读","在\(.applicationName)继续看漫画"],
                    shortTitle:"继续阅读",systemImageName:"book.fill")
    }
}
