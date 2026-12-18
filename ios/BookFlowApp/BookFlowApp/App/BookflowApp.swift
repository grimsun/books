import SwiftUI

@main
struct BookflowApp: App {
    /// One set of stores for the whole app. On iPad every window shows the same library, server
    /// session and reader settings; each window only keeps its own tab and open book.
    @State private var stores = AppStores()

    var body: some Scene {
        WindowGroup {
            RootView(stores: stores)
        }
    }
}

/// The app's shared state, created once per process rather than once per window.
@MainActor
final class AppStores {
    let environment = AppEnvironment.app()
    let readerLibrary = ReaderLibrary.app()
    let readerSettings = ReaderSettings()
    let server = ServerSession.app()
}
