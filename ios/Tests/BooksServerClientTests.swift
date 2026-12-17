import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BookflowCore

private let bookJSON = """
{"id":"a1b2","libraryId":"lib","name":"Гении и аутсайдеры","created":"2026-12-14T19:18:26Z",
 "fileLastModified":"2015-12-28T10:00:00Z","sizeBytes":2182839,"fileHash":"abc",
 "metadata":{"title":"Гении и аутсайдеры","subtitle":null,"summary":"Почему?","language":"ru",
   "authors":[{"name":"Малкольм Гладуэлл","role":"writer"},{"name":"Someone","role":"translator"}],
   "publisher":"Манн","releaseDate":"2009","isbn":"9785916570011","series":null,"seriesIndex":null,"tags":["nonf"]},
 "media":{"status":"READY","mediaType":"application/x-fictionbook+xml","mediaProfile":"EPUB","pagesCount":null},
 "readProgress":{"completed":false,"totalProgression":0.42,"readDate":"2026-12-15T10:00:00.250Z","deviceName":"iPad"},
 "files":[{"rel":"original","href":"/api/v1/books/a1b2/file","mediaType":"application/x-fictionbook+xml"},
          {"rel":"epub","href":"/api/v1/books/a1b2/file/epub","mediaType":"application/epub+zip"}]}
"""

private func signedInClient(_ server: StubServer, token: String = "t1") -> (BooksServerClient, InMemoryBooksServerSessionStore) {
    let store = InMemoryBooksServerSessionStore(BooksServerSession(baseURL: server.baseURL, username: "vlad", token: token))
    let client = BooksServerClient(baseURL: server.baseURL, sessionStore: store, deviceID: "dev-1", deviceName: "iPad Pro",
                                   urlSession: server.urlSession())
    return (client, store)
}

@Suite struct BooksServerClientTests {
    @Test func serverAddressesAreNormalized() {
        #expect(BooksServerClient.serverURL(from: "192.168.1.57")?.absoluteString == "http://192.168.1.57:7080")
        #expect(BooksServerClient.serverURL(from: " books.mainframe.lan:8080/ ")?.absoluteString == "http://books.mainframe.lan:8080")
        #expect(BooksServerClient.serverURL(from: "https://books.tail1234.ts.net")?.absoluteString == "https://books.tail1234.ts.net")
        #expect(BooksServerClient.serverURL(from: "ftp://x") == nil)
        #expect(BooksServerClient.serverURL(from: "") == nil)
    }

    @Test func signInStoresTheSessionAndSignsCovers() async throws {
        let server = StubServer { request in
            #expect(request.url?.path == "/api/v1/sessions")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("vlad:pw".utf8).base64EncodedString())
            #expect(request.jsonBody?["deviceName"] as? String == "iPad Pro")
            return (200, #"{"token":"tok","user":{"id":"u1","username":"vlad","roles":["ADMIN","USER"]}}"#)
        }
        let store = InMemoryBooksServerSessionStore()
        let client = BooksServerClient(baseURL: server.baseURL, sessionStore: store, deviceID: "dev-1", deviceName: "iPad Pro",
                                       urlSession: server.urlSession())
        #expect(!client.isSignedIn)

        let user = try await client.signIn(username: "vlad", password: "pw")

        #expect(user.isAdmin)
        #expect(store.load() == BooksServerSession(baseURL: server.baseURL, username: "vlad", token: "tok"))
        #expect(client.isSignedIn)
        let cover = CoverRequestHeaders.shared.request(for: server.baseURL.appendingPathComponent("api/v1/books/x/thumbnail"))
        #expect(cover.value(forHTTPHeaderField: "X-Auth-Token") == "tok")
    }

    @Test func wrongPassword() async {
        let server = StubServer { _ in (401, #"{"error":{"message":"Unauthorized"}}"#) }
        let client = BooksServerClient(baseURL: server.baseURL, sessionStore: InMemoryBooksServerSessionStore(),
                                       deviceID: "d", deviceName: "n", urlSession: server.urlSession())
        await #expect(throws: BooksServerError.invalidCredentials) { try await client.signIn(username: "vlad", password: "x") }
    }

    @Test func booksBecomeAppBooksWithServerInfo() async throws {
        let server = StubServer { request in
            #expect(request.value(forHTTPHeaderField: "X-Auth-Token") == "t1")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "read_status", value: "IN_PROGRESS")))
            #expect(items.contains(URLQueryItem(name: "sort", value: "readProgress.readDate,desc")))
            return (200, #"{"content":[\#(bookJSON)],"number":0,"size":20,"numberOfElements":1,"totalElements":1,"totalPages":1,"first":true,"last":true,"empty":false}"#)
        }
        let (client, _) = signedInClient(server)

        let page = try await client.books(.continueReading)

        let remote = try #require(page.items.first)
        let book = remote.book
        #expect(book.id == "server:a1b2")
        #expect(remote.serverID == "a1b2")
        #expect(book.title == "Гении и аутсайдеры")
        #expect(book.authors.map(\.name) == ["Малкольм Гладуэлл"])
        #expect(book.isbn13 == "9785916570011")
        #expect(book.publicationYear == 2009)
        #expect(book.coverURL?.absoluteString == server.baseURL.absoluteString + "/api/v1/books/a1b2/thumbnail?v=1451296800")
        #expect(book.server?.mediaProfile == .epub)
        #expect(book.server?.readerFile?.href == "/api/v1/books/a1b2/file/epub")
        #expect(book.server?.language == "ru")
        #expect(remote.progress?.totalProgression == 0.42)
        #expect(page.isLast)
    }

    @Test func expiredSessionSignsOut() async throws {
        let server = StubServer { _ in (401, #"{"error":{"message":"Session expired"}}"#) }
        let (client, store) = signedInClient(server)
        await #expect(throws: BooksServerError.notSignedIn) { _ = try await client.libraries() }
        #expect(store.load() == nil)
        #expect(!client.isSignedIn)
        let cover = CoverRequestHeaders.shared.request(for: server.baseURL.appendingPathComponent("x"))
        #expect(cover.value(forHTTPHeaderField: "X-Auth-Token") == nil)
    }

    @Test func noSessionMeansNoRequest() async {
        let server = StubServer { _ in
            Issue.record("No request should be sent")
            return (500, "")
        }
        let client = BooksServerClient(baseURL: server.baseURL, sessionStore: InMemoryBooksServerSessionStore(),
                                       deviceID: "d", deviceName: "n", urlSession: server.urlSession())
        await #expect(throws: BooksServerError.notSignedIn) { _ = try await client.book(serverID: "x") }
    }

    @Test func progressionReadsAndWritesReadiumLocators() async throws {
        let saved = Counter()
        let server = StubServer { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/books/none/progression"?):
                return (404, #"{"error":{"message":"Not Found"}}"#)
            case ("GET", _):
                return (200, """
                {"modified":"2026-12-15T10:00:00.250Z","device":{"id":"kobo","name":"Phone"},
                 "locator":{"href":"OEBPS/text1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5,"totalProgression":0.42,"position":12}}}
                """)
            case ("PUT", "/api/v1/books/stale/progression"?):
                return (409, #"{"error":{"message":"A newer position is already saved"}}"#)
            case ("PUT", _):
                saved.increment()
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/vnd.readium.progression+json")
                let body = try #require(request.jsonBody)
                #expect((body["locator"] as? [String: Any])?["href"] as? String == "OEBPS/text2.xhtml")
                #expect((body["device"] as? [String: Any])?["id"] as? String == "dev-1")
                #expect((body["device"] as? [String: Any])?["name"] as? String == "iPad Pro")
                #expect(body["modified"] as? String == "2026-12-15T11:00:00.500Z")
                return (204, "")
            default:
                return (500, "")
            }
        }
        let (client, _) = signedInClient(server)

        #expect(try await client.progression(serverID: "none") == nil)
        let progression = try #require(try await client.progression(serverID: "a1b2"))
        #expect(progression.deviceName == "Phone")
        #expect(progression.totalProgression == 0.42)
        #expect(abs(progression.modified.timeIntervalSince1970 - 1_797_328_800.25) < 0.001)
        let locator = try #require(try JSONSerialization.jsonObject(with: Data(progression.locatorJSON.utf8)) as? [String: Any])
        #expect(locator["href"] as? String == "OEBPS/text1.xhtml")

        let locatorJSON = #"{"href":"OEBPS/text2.xhtml","type":"application/xhtml+xml","locations":{"totalProgression":0.6}}"#
        let modified = Date(timeIntervalSince1970: 1_797_332_400.5)
        try await client.saveProgression(serverID: "a1b2", locatorJSON: locatorJSON, modified: modified)
        #expect(saved.value == 1)
        await #expect(throws: BooksServerError.newerProgressionOnServer) {
            try await client.saveProgression(serverID: "stale", locatorJSON: locatorJSON, modified: modified)
        }
        await #expect(throws: BooksServerError.invalidLocator) {
            try await client.saveProgression(serverID: "a1b2", locatorJSON: "not json", modified: modified)
        }
    }

    @Test func downloadsUseTheSessionToken() async throws {
        let server = StubServer { request in
            #expect(request.url?.path == "/api/v1/books/a1b2/file/epub")
            #expect(request.value(forHTTPHeaderField: "X-Auth-Token") == "t1")
            return (200, "PK fake epub")
        }
        let (client, _) = signedInClient(server)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("bookflow-\(UUID().uuidString)/a1b2.epub")
        defer { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

        let file = ServerBookInfo.File(rel: "epub", href: "/api/v1/books/a1b2/file/epub", mediaType: "application/epub+zip")
        try await client.download(file, to: destination)

        #expect(try String(contentsOf: destination, encoding: .utf8) == "PK fake epub")
        let request = try await client.request(for: file)
        #expect(request.url?.absoluteString == server.baseURL.absoluteString + "/api/v1/books/a1b2/file/epub")
    }

    @Test func healthNeedsNoSession() async throws {
        let server = StubServer { request in
            #expect(request.value(forHTTPHeaderField: "X-Auth-Token") == nil)
            return (200, #"{"status":"ok","version":"0.1.0"}"#)
        }
        let health = try await BooksServerClient.health(of: server.baseURL, urlSession: server.urlSession())
        #expect(health == ServerHealth(status: "ok", version: "0.1.0"))
    }

    @Test func mockLibraryTracksProgress() async throws {
        let library = MockHomeLibrary(books: [
            Book(id: "1", title: "Dune", subtitle: nil, authors: [], genres: [], description: nil, coverURL: nil,
                 pageCount: nil, publicationYear: nil, isbn10: nil, isbn13: nil),
        ])
        let book = try #require(try await library.books(ServerBookQuery()).items.first)
        try await library.saveProgression(serverID: book.serverID,
                                          locatorJSON: #"{"href":"a","locations":{"totalProgression":0.3}}"#, modified: Date())
        let reading = try await library.books(.continueReading).items
        #expect(reading.first?.progress?.totalProgression == 0.3)
        try await library.setCompleted(serverID: book.serverID, true)
        #expect(try await library.books(ServerBookQuery(readStatus: .read)).items.count == 1)
    }
}

@Suite struct BrowseClientTests {
    @Test func listsAuthorsAndSeriesAndFiltersBooks() async throws {
        let server = StubServer { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch request.url?.path {
            case "/api/v1/authors":
                #expect(items.first { $0.name == "search" }?.value == "Гладуэлл")
                return (200, #"[{"name":"Малкольм Гладуэлл","booksCount":2,"coverBookId":"a1b2"}]"#)
            case "/api/v1/series":
                #expect(items.isEmpty)
                return (200, #"[{"name":"Dune Chronicles","booksCount":3,"coverBookId":"d1"}]"#)
            case "/api/v1/books":
                #expect(items.first { $0.name == "series" }?.value == "Dune Chronicles")
                #expect(items.first { $0.name == "sort" }?.value == "metadata.numberSort,asc")
                return (200, #"{"content":[],"number":0,"size":200,"totalElements":0,"totalPages":0,"last":true}"#)
            default:
                return (404, "")
            }
        }
        let (client, _) = signedInClient(server)
        let authors = try await client.authors(search: " Гладуэлл ")
        #expect(authors == [ServerBookGroup(name: "Малкольм Гладуэлл", bookCount: 2,
                                            coverURL: server.baseURL.appendingPathComponent("api/v1/books/a1b2/thumbnail"))])
        #expect(try await client.series(search: "").map(\.name) == ["Dune Chronicles"])
        #expect(try await client.books(.books(inSeries: "Dune Chronicles")).items.isEmpty)
        #expect(ServerBookQuery.books(by: "Frank Herbert").queryItems.contains(URLQueryItem(name: "author", value: "Frank Herbert")))
    }
}
