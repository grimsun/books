import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BookflowCore

@Suite struct GrimmoryClientTests {
    @Test func signInStoresTokensAndSendsCredentials() async throws {
        let server = StubServer { request in
            #expect(request.url?.path == "/api/v1/auth/login")
            #expect(request.httpMethod == "POST")
            let body = try #require(request.jsonBody)
            #expect(body["username"] as? String == "ipad")
            #expect(body["password"] as? String == "secret")
            return (200, #"{"accessToken":"a1","refreshToken":"r1","isDefaultPassword":"false"}"#)
        }
        let store = InMemoryGrimmoryTokenStore()
        let client = server.client(store: store)

        try await client.signIn(username: "ipad", password: "secret")

        #expect(store.load() == GrimmoryTokens(accessToken: "a1", refreshToken: "r1"))
        #expect(client.isSignedIn)
    }

    @Test func wrongPasswordIsReportedAsInvalidCredentials() async {
        // Grimmory answers bad credentials with 400, not 401.
        let server = StubServer { _ in (400, #"{"status":400,"message":"Invalid credentials"}"#) }
        let store = InMemoryGrimmoryTokenStore()
        await #expect(throws: GrimmoryError.invalidCredentials) {
            try await server.client(store: store).signIn(username: "ipad", password: "nope")
        }
        #expect(store.load() == nil)
    }

    @Test func booksSendsQueryAndTokenAndDecodesGrimmoryDates() async throws {
        let server = StubServer { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer a1")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "sort", value: "lastReadTime")))
            #expect(items.contains(URLQueryItem(name: "dir", value: "desc")))
            #expect(items.contains(URLQueryItem(name: "libraryId", value: "3")))
            return (200, """
            {"content":[{"id":7,"title":"Гении и аутсайдеры","authors":["Malcolm Gladwell"],
              "readStatus":"READING","readProgress":42.5,"primaryFileType":"FB2",
              "addedOn":"2026-12-14T19:18:26.300395581Z","lastReadTime":"2026-12-14T20:00:00Z",
              "publishedDate":"2009-01-01","coverUpdatedOn":null,"libraryId":3}],
             "page":0,"size":50,"totalElements":1,"totalPages":1,"hasNext":false,"hasPrevious":false}
            """)
        }
        let client = server.client(store: InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1")))

        let page = try await client.books(GrimmoryBookQuery(sort: .lastReadTime, ascending: false, libraryID: 3))

        let book = try #require(page.content.first)
        #expect(book.title == "Гении и аутсайдеры")
        #expect(book.readStatus == .reading)
        #expect(book.readProgress == 42.5)
        #expect(book.primaryFileType == "FB2")
        let added = try #require(book.addedOn)
        #expect(abs(added.timeIntervalSince1970 - 1_797_275_906.300) < 0.001)
        #expect(book.publishedDate != nil)
        #expect(!page.hasNext)
    }

    @Test func expiredTokenRefreshesOnceForConcurrentRequestsAndRetries() async throws {
        let refreshes = Counter()
        let server = StubServer { request in
            if request.url?.path == "/api/v1/auth/refresh" {
                refreshes.increment()
                #expect(request.jsonBody?["refreshToken"] as? String == "r1")
                return (200, #"{"accessToken":"a2","refreshToken":"r2"}"#)
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer a2" else { return (401, "") }
            return (200, "[]")
        }
        let store = InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1"))
        let client = server.client(store: store)

        async let first = client.continueReading()
        async let second = client.recentlyAdded()
        async let third = client.continueReading(limit: 3)
        let results = try await [first, second, third]

        #expect(results.allSatisfy { $0.isEmpty })
        #expect(refreshes.value == 1)
        #expect(store.load() == GrimmoryTokens(accessToken: "a2", refreshToken: "r2"))
    }

    @Test func rejectedRefreshSignsOut() async {
        let server = StubServer { request in
            request.url?.path == "/api/v1/auth/refresh" ? (400, #"{"message":"Invalid or expired refresh token"}"#) : (401, "")
        }
        let store = InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1"))
        await #expect(throws: GrimmoryError.notSignedIn) {
            _ = try await server.client(store: store).book(id: 1)
        }
        #expect(store.load() == nil)
    }

    @Test func requestsWithoutTokensFailBeforeTouchingTheNetwork() async {
        let server = StubServer { _ in
            Issue.record("No request should be sent")
            return (500, "")
        }
        await #expect(throws: GrimmoryError.notSignedIn) {
            _ = try await server.client(store: InMemoryGrimmoryTokenStore()).shelves()
        }
    }

    @Test func progressUsesTheWebReaderShape() async throws {
        let server = StubServer { request in
            #expect(request.httpMethod == "PUT")
            #expect(request.url?.path == "/api/v1/app/books/7/progress")
            let progress = try #require(request.jsonBody?["fileProgress"] as? [String: Any])
            #expect((progress["bookFileId"] as? NSNumber)?.int64Value == 70)
            #expect(progress["positionData"] as? String == "epubcfi(/6/14!/4/2/1:0)")
            #expect(progress["positionHref"] as? String == "chapter3.xhtml")
            #expect((progress["progressPercent"] as? NSNumber)?.doubleValue == 33.3)
            return (200, "")
        }
        let client = server.client(store: InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1")))

        try await client.updateProgress(bookID: 7, .epub(fileID: 70, cfi: "epubcfi(/6/14!/4/2/1:0)",
                                                          href: "chapter3.xhtml", fraction: 0.33333))
    }

    @Test func pageProgressMatchesThePDFReader() {
        let progress = GrimmoryFileProgress.page(fileID: 5, page: 37, pageCount: 412)
        #expect(progress.positionData == "37")
        #expect(progress.positionHref == nil)
        #expect(progress.progressPercent == 9.0)
        #expect(GrimmoryFileProgress.page(fileID: 5, page: 3, pageCount: 0).progressPercent == 0)
        #expect(GrimmoryFileProgress.epub(fileID: 1, cfi: "x", href: nil, fraction: 1.4).progressPercent == 100)
    }

    @Test func statusUpdateAndServerErrors() async throws {
        let server = StubServer { request in
            if request.url?.path.hasSuffix("/status") == true {
                #expect(request.jsonBody?["status"] as? String == "READ")
                return (200, "")
            }
            return (404, #"{"status":404,"message":"Book not found"}"#)
        }
        let client = server.client(store: InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1")))

        try await client.updateStatus(bookID: 7, .read)
        await #expect(throws: GrimmoryError.notFound) { _ = try await client.book(id: 99) }
    }

    @Test func downloadWritesTheFile() async throws {
        let server = StubServer { request in
            #expect(request.url?.path == "/api/v1/books/7/download")
            #expect(request.value(forHTTPHeaderField: "Accept") == "*/*")
            return (200, "%PDF-1.7 fake")
        }
        let client = server.client(store: InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1")))
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("grimmory-tests-\(UUID().uuidString)/7.pdf")
        defer { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

        try await client.download(bookID: 7, to: destination)

        #expect(try String(contentsOf: destination, encoding: .utf8) == "%PDF-1.7 fake")
    }

    @Test func coverRequestsAreSignedAndVersioned() async throws {
        let client = StubServer { _ in (200, "") }
            .client(store: InMemoryGrimmoryTokenStore(.init(accessToken: "a1", refreshToken: "r1")))

        let request = try await client.coverRequest(bookID: 7, size: .thumbnail, version: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(request.url?.path == "/api/v1/media/book/7/thumbnail")
        #expect(request.url?.query == "v=1700000000")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer a1")
    }

    @Test func decodingToleratesNewerServers() throws {
        let json = #"{"id":1,"readStatus":"SOMETHING_NEW","files":[{"id":9,"extension":"epub"}]}"#
        let detail = try GrimmoryJSON.decoder().decode(GrimmoryBookDetail.self, from: Data(json.utf8))
        #expect(detail.readStatus == .unset)
        #expect(detail.files?.first?.extension_ == "epub")
        #expect(GrimmoryJSON.parseDate("2026-12-14T19:18:26.300395581") != nil)
        #expect(GrimmoryJSON.parseDate("2026-12-14T19:18:26+01:00") != nil)
        #expect(GrimmoryJSON.parseDate("2009-05-01") != nil)
        #expect(GrimmoryJSON.parseDate("not a date") == nil)
    }
}

// MARK: - Test server

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// Answers requests for one unique host, so tests can run in parallel.
private struct StubServer {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, String)
    let host = "grimmory-\(UUID().uuidString.lowercased()).test"

    init(handler: @escaping Handler) {
        GrimmoryStubProtocol.register(handler, for: host)
    }

    func client(store: any GrimmoryTokenStore) -> GrimmoryClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GrimmoryStubProtocol.self]
        return GrimmoryClient(baseURL: URL(string: "http://\(host):6060")!, tokenStore: store,
                              session: URLSession(configuration: configuration))
    }
}

private final class GrimmoryStubProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: StubServer.Handler] = [:]

    static func register(_ handler: @escaping StubServer.Handler, for host: String) {
        lock.withLock { handlers[host] = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.withLock { handlers[request.url?.host ?? ""] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.lock.withLock { Self.handlers[request.url?.host ?? ""] }
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream { request.httpBody = Data(reading: stream) }
        do {
            let (status, body) = try handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension Data {
    init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            append(buffer, count: read)
        }
    }
}

private extension URLRequest {
    var jsonBody: [String: Any]? {
        httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
