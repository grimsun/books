import SwiftUI

struct RootView: View {
    let stores: AppStores
    /// Per window, so each iPad window can have its own book open.
    @State private var reader = ReaderPresenter()

    private var environment: AppEnvironment { stores.environment }
    private var readerLibrary: ReaderLibrary { stores.readerLibrary }
    private var readerSettings: ReaderSettings { stores.readerSettings }
    private var server: ServerSession { stores.server }

    var body: some View {
        Group {
            if environment.session.hasCompletedOnboarding {
                MainTabView(environment: environment)
            } else {
                NavigationStack {
                    OnboardingView(environment: environment)
                }
            }
        }
        .fullScreenCover(item: $reader.document, onDismiss: reader.didClose) { document in
            ReaderView(document: document, settings: readerSettings)
                .tint(Color.bookflowGreen)
        }
        .tint(Color.bookflowGreen)
        .environment(readerLibrary)
        .environment(readerSettings)
        .environment(server)
        .environment(reader)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            CoverImagePipeline.shared.discardDecodedImages()
        }
        #if DEBUG
        .overlay(alignment: .bottomLeading) {
            if ProcessInfo.processInfo.environment["BOOKFLOW_UI_TESTING"] == "1" {
                Text("Network requests")
                    .font(.system(size: 1))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier("ui-test-network-request-count")
                    .accessibilityValue(String(NetworkDiagnostics.shared.requestCount))
                    .allowsHitTesting(false)
            }
        }
        #endif
    }
}

private enum MainTab: String, Hashable {
    case home, library, discover, profile
}

/// Tab bar on iPhone and in narrow windows; a sidebar on a full-width iPad.
private struct MainTabView: View {
    let environment: AppEnvironment
    @SceneStorage("main-tab") private var selection: MainTab = .home

    var body: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "house", value: MainTab.home) {
                NavigationStack {
                    HomeView(environment: environment)
                }
            }

            Tab("Library", systemImage: "books.vertical", value: MainTab.library) {
                NavigationStack {
                    LibraryView(environment: environment)
                }
            }

            Tab("Search", systemImage: "magnifyingglass", value: MainTab.discover) {
                NavigationStack {
                    SearchView(environment: environment)
                }
            }

            Tab("Profile", systemImage: "person", value: MainTab.profile) {
                NavigationStack {
                    ProfileView(environment: environment)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
