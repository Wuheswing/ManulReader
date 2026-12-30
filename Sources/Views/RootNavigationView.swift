import SwiftUI

enum SidebarTab: String, CaseIterable, Identifiable {
    case bookshelf = "书房"
    case sources = "网盘与书库"
    case settings = "设置"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .bookshelf: return "books.vertical"
        case .sources: return "cloud"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct RootNavigationView: View {
    @EnvironmentObject private var store: BookshelfStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedTab: SidebarTab = .bookshelf

    private var palette: ManulPalette {
        ManulPalette.palette(for: store.settings.appearance)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if sizeClass == .regular {
                    NavigationSplitView {
                        List(SidebarTab.allCases, selection: Binding(
                            get: { Optional(selectedTab) },
                            set: { if let val = $0 { selectedTab = val } }
                        )) { tab in
                            Label(tab.rawValue, systemImage: tab.systemImage)
                                .tag(tab)
                        }
                        .navigationTitle("漫糯 Manul")
                        .listStyle(.sidebar)
                        .scrollContentBackground(.hidden)
                        .background(palette.background)
                    } detail: {
                        NavigationStack {
                            tabContent(for: selectedTab)
                        }
                    }
                } else {
                    TabView(selection: $selectedTab) {
                        ForEach(SidebarTab.allCases) { tab in
                            NavigationStack {
                                tabContent(for: tab)
                            }
                            .tabItem {
                                Label(tab.rawValue, systemImage: tab.systemImage)
                            }
                            .tag(tab)
                        }
                    }
                }
            }
            .tint(palette.accent)
            .preferredColorScheme(palette.preferredColorScheme)

            if let toast = store.toastMessage {
                ManulToastBanner(message: toast, isError: store.toastIsError)
                    .padding(.bottom, sizeClass == .regular ? 24 : 68)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: store.toastMessage)
            }
        }
        .fullScreenCover(item: $store.activeReading) { context in
            ReaderContainerView(context: context)
                .environmentObject(store)
        }
    }

    @ViewBuilder
    private func tabContent(for tab: SidebarTab) -> some View {
        switch tab {
        case .bookshelf:
            BookshelfView()
        case .sources:
            SourcesView()
        case .settings:
            SettingsView()
        }
    }
}
