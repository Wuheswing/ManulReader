import SwiftUI

@main
struct ManulReaderApp: App {
    @StateObject private var store = BookshelfStore()

    var body: some Scene {
        WindowGroup {
            RootNavigationView()
                .environmentObject(store)
        }
    }
}
