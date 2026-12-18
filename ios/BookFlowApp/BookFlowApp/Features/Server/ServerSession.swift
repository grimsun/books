import Foundation
import Observation
import UIKit

/// The app's connection to the home books server: sign-in state, the server's books, downloads,
/// and reading-position sync. Screens read it from the SwiftUI environment.
@Observable
@MainActor
final class ServerSession {
    private(set) var client: BooksServerClient?
    private(set) var username: String?
    private(set) var books: [RemoteBook] = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    /// Server IDs being downloaded.
    private(set) var downloading: Set<String> = []
    /// File names in the downloads folder. Listed once and kept up to date, so a grid of tiles
    /// doesn't ask the file system about every book each time it draws.
    private(set) var downloadedFiles: Set<String> = []

    @ObservationIgnored private let sessionStore: any BooksServerSessionStore
    @ObservationIgnored private let filesFolder: URL
    @ObservationIgnored private let defaults: UserDefaults

    init(sessionStore: any BooksServerSessionStore, filesFolder: URL, defaults: UserDefaults) {
        self.sessionStore = sessionStore
        self.filesFolder = filesFolder
        self.defaults = defaults
        try? FileManager.default.createDirectory(at: filesFolder, withIntermediateDirectories: true)
        var folder = filesFolder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        downloadedFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: filesFolder.path)) ?? [])
        if let session = sessionStore.load() {
            client = makeClient(baseURL: session.baseURL)
            username = session.username
        }
    }

    static func app() -> ServerSession {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        if ProcessInfo.processInfo.environment["BOOKFLOW_UI_TESTING"] == "1" {
            return ServerSession(sessionStore: InMemoryBooksServerSessionStore(),
                                 filesFolder: FileManager.default.temporaryDirectory.appendingPathComponent("BookflowUITests/ServerBooks"),
                                 defaults: UserDefaults(suiteName: "Bookflow.UITests")!)
        }
        #endif
        #if canImport(Security)
        let store: any BooksServerSessionStore = KeychainSessionStore()
        #else
        let store: any BooksServerSessionStore = InMemoryBooksServerSessionStore()
        #endif
        return ServerSession(sessionStore: store, filesFolder: support.appendingPathComponent("Bookflow/ServerBooks"),
                             defaults: .standard)
    }

    var isSignedIn: Bool { client?.isSignedIn ?? false }
    var serverURL: URL? { client?.baseURL ?? sessionStore.load()?.baseURL }

    /// The last address typed in Settings, to prefill the form.
    var lastServerAddress: String {
        get { defaults.string(forKey: "server.lastAddress") ?? "" }
        set { defaults.set(newValue, forKey: "server.lastAddress") }
    }

    // MARK: Sign-in

    func checkServer(address: String) async throws -> ServerHealth {
        guard let url = BooksServerClient.serverURL(from: address) else { throw BooksServerError.invalidServerURL }
        return try await BooksServerClient.health(of: url)
    }

    func signIn(address: String, username: String, password: String) async throws {
        guard let url = BooksServerClient.serverURL(from: address) else { throw BooksServerError.invalidServerURL }
        let client = makeClient(baseURL: url)
        let user = try await client.signIn(username: username, password: password)
        lastServerAddress = address
        self.client = client
        self.username = user.username
        books = []
        await refresh()
    }

    func signOut() async {
        await client?.signOut()
        client = nil
        username = nil
        books = []
        loadError = nil
    }

    // MARK: Books

    func refresh() async {
        guard let client, client.isSignedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var query = ServerBookQuery()
            query.size = 200
            var all: [RemoteBook] = []
            while true {
                let page = try await client.books(query)
                all += page.items
                if page.isLast || page.items.isEmpty || query.page >= 50 { break }
                query.page += 1
            }
            books = all
            loadError = nil
        } catch BooksServerError.notSignedIn {
            username = nil
            loadError = BooksServerError.notSignedIn.localizedDescription
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: Files

    func format(of remote: RemoteBook) -> ReadableBook.Format {
        remote.book.server?.mediaProfile == .pdf ? .pdf : .epub
    }

    func localFile(for remote: RemoteBook) -> URL {
        filesFolder.appendingPathComponent(Self.safeName(remote.serverID) + "." + format(of: remote).rawValue)
    }

    func isDownloaded(_ remote: RemoteBook) -> Bool {
        downloadedFiles.contains(localFile(for: remote).lastPathComponent)
    }

    func removeDownload(_ remote: RemoteBook) {
        let file = localFile(for: remote)
        try? FileManager.default.removeItem(at: file)
        downloadedFiles.remove(file.lastPathComponent)
    }

    /// Downloads the book if needed, picks the newer of the local and server positions, and returns
    /// a document whose position changes are saved locally and sent to the server.
    func prepareToRead(_ remote: RemoteBook) async throws -> ReaderDocument {
        guard let client else { throw BooksServerError.notSignedIn }
        let serverID = remote.serverID
        let destination = localFile(for: remote)
        if !FileManager.default.fileExists(atPath: destination.path) {
            guard let file = remote.book.server?.readerFile else { throw BooksServerError.notFound }
            downloading.insert(serverID)
            defer { downloading.remove(serverID) }
            try await client.download(file, to: destination)
            downloadedFiles.insert(destination.lastPathComponent)
        }

        let local = localPosition(serverID: serverID)
        // Offline is fine: read from the local position.
        let server = try? await client.progression(serverID: serverID)
        // The list may be older than a KOReader sync, so ask for this book's progress again.
        let remote = (try? await client.book(serverID: serverID)) ?? remote
        if let index = books.firstIndex(where: { $0.serverID == serverID }) { books[index] = remote }
        var start: String?
        var fraction: Double?
        if let server, server.modified > (local?.modified ?? .distantPast) {
            start = server.locatorJSON
        } else {
            start = local?.locatorJSON
        }
        // KOReader sync (KOReader, Readest) saves a fraction without a Readium locator. Use it when
        // it is newer than anything with a locator.
        if let progress = remote.progress, !progress.completed, progress.totalProgression > 0,
           progress.readDate > max(server?.modified ?? .distantPast, local?.modified ?? .distantPast) {
            start = nil
            fraction = progress.totalProgression
        }

        return ReaderDocument(
            id: remote.id, title: remote.book.title, format: format(of: remote), fileURL: destination,
            initialLocatorJSON: start, initialProgression: fraction,
            savePosition: { [weak self] json, progression in
                self?.savePosition(serverID: serverID, locatorJSON: json, totalProgression: progression)
            })
    }

    // MARK: Position sync

    private struct LocalPosition: Codable {
        let locatorJSON: String
        let modified: Date
        let totalProgression: Double?
        var synced: Bool
    }

    private func localPosition(serverID: String) -> LocalPosition? {
        defaults.data(forKey: positionKey(serverID)).flatMap { try? JSONDecoder().decode(LocalPosition.self, from: $0) }
    }

    private func storeLocalPosition(_ position: LocalPosition, serverID: String) {
        defaults.set(try? JSONEncoder().encode(position), forKey: positionKey(serverID))
    }

    private func positionKey(_ serverID: String) -> String { "server.position." + serverID }

    private func savePosition(serverID: String, locatorJSON: String, totalProgression: Double?) {
        let position = LocalPosition(locatorJSON: locatorJSON, modified: Date(), totalProgression: totalProgression, synced: false)
        storeLocalPosition(position, serverID: serverID)
        Task { await self.push(serverID: serverID) }
    }

    /// Sends unsynced positions, e.g. after the app comes back online.
    func pushPendingPositions() async {
        for remote in books where localPosition(serverID: remote.serverID)?.synced == false {
            await push(serverID: remote.serverID)
        }
    }

    private func push(serverID: String) async {
        guard let client, var position = localPosition(serverID: serverID), !position.synced else { return }
        do {
            try await client.saveProgression(serverID: serverID, locatorJSON: position.locatorJSON, modified: position.modified)
            position.synced = true
        } catch BooksServerError.newerProgressionOnServer {
            // Another device read further; the next open starts from the server's position.
            position.synced = true
        } catch {
            return // stays unsynced, retried later
        }
        // Don't overwrite a newer local save that happened while the request was in flight.
        if localPosition(serverID: serverID)?.modified == position.modified {
            storeLocalPosition(position, serverID: serverID)
        }
    }

    private func makeClient(baseURL: URL) -> BooksServerClient {
        BooksServerClient(baseURL: baseURL, sessionStore: sessionStore, deviceID: deviceID, deviceName: UIDevice.current.name)
    }

    private var deviceID: String {
        if let id = defaults.string(forKey: "server.deviceID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "server.deviceID")
        return id
    }

    private static func safeName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }
}
