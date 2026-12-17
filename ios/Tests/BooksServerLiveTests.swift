import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BookflowCore

/// Runs the client against a real books server when BOOKFLOW_SERVER_URL, BOOKFLOW_SERVER_USER and
/// BOOKFLOW_SERVER_PASSWORD are set (see scripts/test-client-against-server.sh). It writes and then
/// clears a reading position and a highlight on the first book.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BOOKFLOW_SERVER_URL"] != nil))
struct BooksServerLiveTests {
    @Test func signInBrowseDownloadAndSync() async throws {
        let environment = ProcessInfo.processInfo.environment
        let baseURL = try #require(BooksServerClient.serverURL(from: environment["BOOKFLOW_SERVER_URL"] ?? ""))
        let health = try await BooksServerClient.health(of: baseURL)
        #expect(health.status == "ok")

        let client = BooksServerClient(baseURL: baseURL, sessionStore: InMemoryBooksServerSessionStore(),
                                       deviceID: "live-test", deviceName: "Live test")
        try await client.signIn(username: environment["BOOKFLOW_SERVER_USER"] ?? "", password: environment["BOOKFLOW_SERVER_PASSWORD"] ?? "")

        let page = try await client.books(ServerBookQuery())
        #expect(page.totalItems > 0)
        for remote in page.items {
            print("•", remote.book.title, "—", remote.book.authorLine, "—", remote.book.server?.mediaProfile.rawValue ?? "?")
        }

        let authors = try await client.authors(search: nil)
        #expect(!authors.isEmpty)
        if let author = authors.first {
            #expect(try await client.books(.books(by: author.name)).totalItems == author.bookCount)
        }

        let first = try #require(page.items.first(where: { $0.book.server?.mediaProfile == .epub }) ?? page.items.first)
        let detail = try await client.book(serverID: first.serverID)
        let file = try #require(detail.book.server?.readerFile)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await client.download(file, to: destination)
        let header = try FileHandle(forReadingFrom: destination).read(upToCount: 4) ?? Data()
        #expect(header.starts(with: Data("PK".utf8)) || header.starts(with: Data("%PDF".utf8)))

        let locator = #"{"href":"OEBPS/text1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1,"totalProgression":0.25}}"#
        try await client.saveProgression(serverID: first.serverID, locatorJSON: locator, modified: Date())
        let progression = try #require(try await client.progression(serverID: first.serverID))
        #expect(progression.totalProgression == 0.25)
        #expect(progression.deviceName == "Live test")
        let reading = try await client.books(.continueReading)
        #expect(reading.items.contains { $0.serverID == first.serverID })

        // Highlights: two devices sync through the server, then the highlight is deleted again.
        let ipad = AnnotationStore(storageURL: nil)
        let phone = AnnotationStore(storageURL: nil)
        let key = baseURL.absoluteString
        try await phone.sync(with: client, serverKey: key)
        let highlight = await ipad.add(bookID: first.book.id, locatorJSON: locator, note: "Live test note")
        #expect(try await ipad.sync(with: client, serverKey: key).pushed == 1)
        #expect(try await phone.sync(with: client, serverKey: key).pulled >= 1)
        #expect(await phone.annotations(bookID: first.book.id).map(\.note) == ["Live test note"])
        await phone.delete(id: highlight.id)
        try await phone.sync(with: client, serverKey: key)
        try await ipad.sync(with: client, serverKey: key)
        #expect(await ipad.annotations(bookID: first.book.id).isEmpty)

        try await client.setCompleted(serverID: first.serverID, false)
        #expect(try await client.progression(serverID: first.serverID) == nil)
        await client.signOut()
        #expect(!client.isSignedIn)
    }
}
