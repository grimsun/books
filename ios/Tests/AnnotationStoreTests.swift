import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BookflowCore

private func locator(_ progression: Double, text: String = "The spice must flow") -> String {
    #"{"href":"ch1.xhtml","type":"application/xhtml+xml","title":"Chapter 1","locations":{"totalProgression":\#(progression)},"text":{"highlight":"\#(text)"}}"#
}

/// A clock tests can move, so "later" edits are unambiguous.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_797_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval = 10) { lock.withLock { current += seconds } }
}

@Suite struct BookAnnotationTests {
    @Test func readsTheLocatorAndOrdersByPosition() throws {
        let late = BookAnnotation(bookID: "server:1", locatorJSON: locator(0.8, text: "late"))
        let early = BookAnnotation(bookID: "server:1", locatorJSON: locator(0.2, text: "early"))
        var gone = BookAnnotation(bookID: "server:1", locatorJSON: locator(0.1))
        gone.deleted = true
        #expect(late.highlightText == "late")
        #expect(late.totalProgression == 0.8)
        #expect(late.chapterTitle == "Chapter 1")
        #expect(late.serverBookID == "1")
        #expect(BookAnnotation(bookID: "local-1", locatorJSON: "{}").serverBookID == nil)
        #expect([late, gone, early].inReadingOrder.map(\.highlightText) == ["early", "late"])
    }

    @Test func unknownStylesAndColoursFromOtherClientsStillDecode() throws {
        let saved = BookAnnotation(bookID: "server:1", locatorJSON: locator(0.5), style: .underline, color: .blue)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        json["style"] = "squiggle"
        json["color"] = "orange"
        let decoded = try JSONDecoder().decode(BookAnnotation.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.style == .highlight)
        #expect(decoded.color == .yellow)
    }
}

@Suite struct AnnotationStoreTests {
    private func library() -> MockHomeLibrary {
        MockHomeLibrary(books: [TestBooks.make("a", title: "Dune"), TestBooks.make("b", title: "Emma")])
    }

    @Test func editsPersistAndOnlyHomeLibraryBooksQueueForSync() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("annotations-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AnnotationStore(storageURL: url)
        let highlight = await store.add(bookID: "server:mock-0", locatorJSON: locator(0.3), note: "  ")
        #expect(highlight.note == nil)
        let local = await store.add(bookID: "device:abc", locatorJSON: locator(0.5))
        #expect(await store.hasPendingChanges)
        await store.update(id: highlight.id, color: .green, note: "Worth rereading")
        await store.delete(id: local.id)

        let reopened = AnnotationStore(storageURL: url)
        let saved = await reopened.annotations(bookID: "server:mock-0")
        #expect(saved.map(\.color) == [.green])
        #expect(saved.first?.note == "Worth rereading")
        #expect(saved.first.map { $0.modified > $0.created } == true)
        #expect(await reopened.annotations(bookID: "device:abc").isEmpty)
        #expect(await reopened.allAnnotations().count == 1)
        #expect(await store.update(id: local.id, note: "gone") == nil)
    }

    @Test func twoDevicesStayInStep() async throws {
        let server = library()
        let clock = TestClock()
        let ipad = AnnotationStore(storageURL: nil, now: { clock.now })
        let iphone = AnnotationStore(storageURL: nil, now: { clock.now })

        let highlight = await ipad.add(bookID: "server:mock-0", locatorJSON: locator(0.3))
        #expect(try await ipad.sync(with: server, serverKey: "home") == .init(pushed: 1, pulled: 1))
        #expect(try await iphone.sync(with: server, serverKey: "home").pulled == 1)
        #expect(await iphone.annotations(bookID: "server:mock-0").map(\.id) == [highlight.id])

        clock.advance()
        await iphone.update(id: highlight.id, note: "From the phone")
        try await iphone.sync(with: server, serverKey: "home")
        try await ipad.sync(with: server, serverKey: "home")
        #expect(await ipad.annotations(bookID: "server:mock-0").first?.note == "From the phone")

        clock.advance()
        await ipad.delete(id: highlight.id)
        try await ipad.sync(with: server, serverKey: "home")
        try await iphone.sync(with: server, serverKey: "home")
        #expect(await iphone.annotations(bookID: "server:mock-0").isEmpty)
        #expect(await ipad.hasPendingChanges == false)
        #expect(await iphone.hasPendingChanges == false)
    }

    @Test func theLaterEditWinsOnBothDevices() async throws {
        let server = library()
        let clock = TestClock()
        let ipad = AnnotationStore(storageURL: nil, now: { clock.now })
        let iphone = AnnotationStore(storageURL: nil, now: { clock.now })
        let highlight = await ipad.add(bookID: "server:mock-1", locatorJSON: locator(0.5))
        try await ipad.sync(with: server, serverKey: "home")
        try await iphone.sync(with: server, serverKey: "home")

        // Both edit offline; the phone's edit is later, and the iPad syncs first.
        clock.advance()
        await ipad.update(id: highlight.id, color: .pink)
        clock.advance()
        await iphone.update(id: highlight.id, color: .blue)
        try await ipad.sync(with: server, serverKey: "home")
        let phoneReport = try await iphone.sync(with: server, serverKey: "home")
        #expect(phoneReport.pushed == 1)
        try await ipad.sync(with: server, serverKey: "home")
        #expect(await ipad.annotations(bookID: "server:mock-1").first?.color == .blue)
        #expect(await iphone.annotations(bookID: "server:mock-1").first?.color == .blue)

        // The iPad edits, then the phone edits later and syncs first: the iPad's push is refused and it
        // takes the server's copy.
        await ipad.update(id: highlight.id, color: .green)
        clock.advance()
        await iphone.update(id: highlight.id, note: "newest")
        try await iphone.sync(with: server, serverKey: "home")
        let report = try await ipad.sync(with: server, serverKey: "home")
        #expect(report.overridden == 1)
        #expect(await ipad.annotations(bookID: "server:mock-1").first?.note == "newest")
        #expect(await ipad.annotations(bookID: "server:mock-1").first?.color == .blue)
    }

    @Test func offlineEditsWaitAndBooksOffTheServerStayLocal() async throws {
        let server = library()
        let store = AnnotationStore(storageURL: nil)
        await store.add(bookID: "server:mock-0", locatorJSON: locator(0.1))
        await store.add(bookID: "server:removed", locatorJSON: locator(0.2))
        await server.simulateFailure(.unreachable)
        await #expect(throws: BooksServerError.unreachable) {
            try await store.sync(with: server, serverKey: "home")
        }
        #expect(await store.hasPendingChanges)

        await server.simulateFailure(nil)
        let report = try await store.sync(with: server, serverKey: "home")
        #expect(report.pushed == 1)
        #expect(await store.hasPendingChanges == false)
        #expect(await store.annotations(bookID: "server:removed").count == 1)
    }

    @Test func switchingServersStartsAFreshPull() async throws {
        let first = library()
        let second = library()
        let store = AnnotationStore(storageURL: nil)
        let other = AnnotationStore(storageURL: nil)
        await other.add(bookID: "server:mock-0", locatorJSON: locator(0.4))
        try await other.sync(with: second, serverKey: "second")
        try await store.sync(with: first, serverKey: "first")
        #expect(try await store.sync(with: second, serverKey: "second").pulled == 1)
    }
}

@Suite struct AnnotationClientTests {
    private func client(_ server: StubServer) -> BooksServerClient {
        let store = InMemoryBooksServerSessionStore(BooksServerSession(baseURL: server.baseURL, username: "vlad", token: "t1"))
        return BooksServerClient(baseURL: server.baseURL, sessionStore: store, deviceID: "dev-1", deviceName: "iPad Pro",
                                 urlSession: server.urlSession())
    }

    private static let annotationJSON = """
    {"id":"A-1","bookId":"b1","locator":{"href":"ch1.xhtml","locations":{"totalProgression":0.4},"text":{"highlight":"Hi"}},
     "style":"underline","color":"green","note":"Note","created":"2026-12-16T09:00:00.000Z",
     "modified":"2026-12-16T10:00:00.250Z","deleted":false,"device":{"id":"x","name":"iPhone"}}
    """

    @Test func downloadsTheMarkdownExport() async throws {
        let server = StubServer { request in
            #expect(request.url?.path == "/api/v1/books/b1/annotations/export.md")
            return (200, "# Dune\n\n> The spice must flow\n")
        }
        #expect(try await client(server).highlightsMarkdown(serverID: "b1") == "# Dune\n\n> The spice must flow\n")
    }

    @Test func pullsChangesIncludingDeletions() async throws {
        let server = StubServer { request in
            #expect(request.url?.path == "/api/v1/annotations")
            #expect(request.url?.query == "since=2026-12-16T08:00:00.000Z")
            #expect(request.value(forHTTPHeaderField: "X-Auth-Token") == "t1")
            return (200, """
            {"annotations":[\(Self.annotationJSON),
              {"id":"gone","bookId":"b1","created":"2026-12-16T09:00:00.000Z","modified":"2026-12-16T11:00:00.000Z","deleted":true}],
             "serverTime":"2026-12-16T12:00:00.000Z"}
            """)
        }
        let changes = try await client(server).annotationChanges(since: "2026-12-16T08:00:00.000Z")
        #expect(changes.serverTime == "2026-12-16T12:00:00.000Z")
        #expect(changes.annotations.count == 2)
        let first = try #require(changes.annotations.first)
        #expect(first.bookID == "server:b1")
        #expect(first.style == .underline)
        #expect(first.color == .green)
        #expect(first.highlightText == "Hi")
        #expect(first.deviceName == "iPhone")
        #expect(changes.annotations.last?.deleted == true)
        #expect(changes.annotations.last?.locatorJSON == nil)
    }

    @Test func pushesSavesConflictsAndDeletes() async throws {
        let calls = Counter()
        let server = StubServer { request in
            calls.increment()
            #expect(request.url?.path == "/api/v1/books/b1/annotations/A-1")
            switch request.httpMethod {
            case "PUT":
                let body = try #require(request.jsonBody)
                #expect(body["color"] as? String == "green")
                #expect(body["note"] as? String == "Note")
                #expect((body["device"] as? [String: Any])?["name"] as? String == "iPad Pro")
                #expect((body["locator"] as? [String: Any])?["href"] as? String == "ch1.xhtml")
                return calls.value == 1 ? (200, Self.annotationJSON) : (409, Self.annotationJSON)
            case "DELETE":
                #expect(request.url?.query?.hasPrefix("modified=") == true)
                return (204, "")
            default:
                return (405, "")
            }
        }
        let client = client(server)
        var annotation = BookAnnotation(id: "A-1", bookID: "server:b1", locatorJSON: #"{"href":"ch1.xhtml"}"#,
                                        color: .green, note: "Note")
        guard case .saved(let saved) = try await client.pushAnnotation(annotation) else {
            Issue.record("expected saved")
            return
        }
        #expect(saved.deviceName == "iPhone")
        guard case .newerOnServer(let newer) = try await client.pushAnnotation(annotation) else {
            Issue.record("expected a conflict")
            return
        }
        #expect(newer.note == "Note")
        annotation.deleted = true
        annotation.locatorJSON = nil
        #expect(try await client.pushAnnotation(annotation) == .saved(annotation))

        let local = BookAnnotation(bookID: "device:1", locatorJSON: #"{"href":"x"}"#)
        await #expect(throws: BooksServerError.notFound) { _ = try await client.pushAnnotation(local) }
    }
}
