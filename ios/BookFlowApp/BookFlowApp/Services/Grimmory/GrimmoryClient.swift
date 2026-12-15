import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where the app keeps the signed-in tokens. The app uses the Keychain; tests use memory.
nonisolated protocol GrimmoryTokenStore: Sendable {
    func load() -> GrimmoryTokens?
    func save(_ tokens: GrimmoryTokens?)
}

nonisolated final class InMemoryGrimmoryTokenStore: GrimmoryTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: GrimmoryTokens?

    init(_ tokens: GrimmoryTokens? = nil) { self.tokens = tokens }

    func load() -> GrimmoryTokens? { lock.withLock { tokens } }
    func save(_ tokens: GrimmoryTokens?) { lock.withLock { self.tokens = tokens } }
}

/// Talks to a Grimmory server. Access tokens are short-lived: on a 401 the client refreshes once,
/// shared by every request waiting on it, and retries. A failed refresh signs the user out.
actor GrimmoryClient {
    nonisolated let baseURL: URL
    private let tokenStore: any GrimmoryTokenStore
    private let session: URLSession
    private let decoder = GrimmoryJSON.decoder()
    private let encoder = GrimmoryJSON.encoder()
    private var refreshTask: Task<GrimmoryTokens, Error>?

    init(baseURL: URL, tokenStore: any GrimmoryTokenStore, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.tokenStore = tokenStore
        self.session = session
    }

    nonisolated var isSignedIn: Bool { tokenStore.load() != nil }

    // MARK: Session

    func signIn(username: String, password: String) async throws {
        nonisolated struct Body: Encodable { let username: String; let password: String }
        let request = try jsonRequest("api/v1/auth/login", method: "POST", body: Body(username: username, password: password))
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 200: tokenStore.save(try decodeTokens(data))
        case 400, 401: throw GrimmoryError.invalidCredentials
        default: throw error(for: response, data: data)
        }
    }

    func signOut() {
        refreshTask?.cancel()
        refreshTask = nil
        tokenStore.save(nil)
    }

    // MARK: Books

    func books(_ query: GrimmoryBookQuery = GrimmoryBookQuery()) async throws -> GrimmoryPage<GrimmoryBookSummary> {
        try await get("api/v1/app/books", query: query.queryItems)
    }

    func search(_ text: String, page: Int = 0, size: Int = 20) async throws -> GrimmoryPage<GrimmoryBookSummary> {
        try await get("api/v1/app/books/search", query: [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "size", value: String(size)),
        ])
    }

    func continueReading(limit: Int = 10) async throws -> [GrimmoryBookSummary] {
        try await get("api/v1/app/books/continue-reading", query: [URLQueryItem(name: "limit", value: String(limit))])
    }

    func recentlyAdded(limit: Int = 10) async throws -> [GrimmoryBookSummary] {
        try await get("api/v1/app/books/recently-added", query: [URLQueryItem(name: "limit", value: String(limit))])
    }

    func book(id: Int64) async throws -> GrimmoryBookDetail {
        try await get("api/v1/app/books/\(id)")
    }

    func shelves() async throws -> [GrimmoryShelfSummary] {
        try await get("api/v1/app/shelves")
    }

    func updateProgress(bookID: Int64, _ progress: GrimmoryFileProgress, finishedAt: Date? = nil) async throws {
        nonisolated struct Body: Encodable { let fileProgress: GrimmoryFileProgress; let dateFinished: Date? }
        try await sendAuthorized(jsonRequest("api/v1/app/books/\(bookID)/progress", method: "PUT",
                                             body: Body(fileProgress: progress, dateFinished: finishedAt)))
    }

    func updateStatus(bookID: Int64, _ status: GrimmoryReadStatus) async throws {
        nonisolated struct Body: Encodable { let status: GrimmoryReadStatus }
        try await sendAuthorized(jsonRequest("api/v1/app/books/\(bookID)/status", method: "PUT", body: Body(status: status)))
    }

    /// Downloads the book's primary file and moves it to `destination`, replacing any older copy.
    func download(bookID: Int64, to destination: URL) async throws {
        let request = makeRequest("api/v1/books/\(bookID)/download", accept: "*/*")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if canImport(FoundationNetworking)
        let (data, _) = try await authorizedData(for: request)
        try data.write(to: destination, options: .atomic)
        #else
        let (temporary, response) = try await authorized(request) { try await self.session.download(for: $0) }
        guard response.statusCode == 200 else {
            try? fileManager.removeItem(at: temporary)
            throw error(for: response, data: nil)
        }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: temporary, to: destination)
        #endif
    }

    /// A signed request for a cover. `version` (the book's `coverUpdatedOn`) keeps HTTP caches fresh
    /// when a cover changes, without the token ending up in the cache key.
    func coverRequest(bookID: Int64, size: GrimmoryCoverSize, version: Date?) throws -> URLRequest {
        let path = size == .thumbnail ? "api/v1/media/book/\(bookID)/thumbnail" : "api/v1/media/book/\(bookID)/cover"
        let query = version.map { [URLQueryItem(name: "v", value: String(Int64($0.timeIntervalSince1970)))] } ?? []
        var request = makeRequest(path, query: query, accept: "image/*")
        guard let tokens = tokenStore.load() else { throw GrimmoryError.notSignedIn }
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: Plumbing

    private func get<Value: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Value {
        let (data, _) = try await authorizedData(for: makeRequest(path, query: query))
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw GrimmoryError.invalidResponse
        }
    }

    private func sendAuthorized(_ request: URLRequest) async throws {
        _ = try await authorizedData(for: request)
    }

    private func authorizedData(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await authorized(request) { try await self.session.data(for: $0) }
        guard (200..<300).contains(response.statusCode) else { throw error(for: response, data: data) }
        return (data, response)
    }

    /// Sends with the current access token; on 401 refreshes once and retries.
    private func authorized<Payload: Sendable>(
        _ request: URLRequest,
        perform: @Sendable (URLRequest) async throws -> (Payload, URLResponse)
    ) async throws -> (Payload, HTTPURLResponse) {
        guard let tokens = tokenStore.load() else { throw GrimmoryError.notSignedIn }
        let first = try await transport { try await perform(Self.signed(request, with: tokens)) }
        guard first.1.statusCode == 401 else { return first }
        let refreshed = try await refreshedTokens(after: tokens)
        let second = try await transport { try await perform(Self.signed(request, with: refreshed)) }
        if second.1.statusCode == 401 {
            signOut()
            throw GrimmoryError.notSignedIn
        }
        return second
    }

    private func refreshedTokens(after stale: GrimmoryTokens) async throws -> GrimmoryTokens {
        // Another request may already have refreshed while this one was in flight.
        if let current = tokenStore.load(), current != stale { return current }
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await self.performRefresh(using: stale.refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh(using refreshToken: String) async throws -> GrimmoryTokens {
        nonisolated struct Body: Encodable { let refreshToken: String }
        let request = try jsonRequest("api/v1/auth/refresh", method: "POST", body: Body(refreshToken: refreshToken))
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 200:
            let tokens = try decodeTokens(data)
            tokenStore.save(tokens)
            return tokens
        case 400, 401, 403:
            signOut()
            throw GrimmoryError.notSignedIn
        default:
            throw error(for: response, data: data)
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await transport { try await self.session.data(for: request) }
    }

    private func transport<Payload>(_ body: () async throws -> (Payload, URLResponse)) async throws -> (Payload, HTTPURLResponse) {
        let result: (Payload, URLResponse)
        do {
            result = try await body()
        } catch let error as URLError where error.code != .cancelled {
            throw GrimmoryError.unreachable
        }
        guard let http = result.1 as? HTTPURLResponse else { throw GrimmoryError.invalidResponse }
        return (result.0, http)
    }

    private func decodeTokens(_ data: Data) throws -> GrimmoryTokens {
        guard let tokens = try? decoder.decode(GrimmoryTokens.self, from: data) else { throw GrimmoryError.invalidResponse }
        return tokens
    }

    private func error(for response: HTTPURLResponse, data: Data?) -> GrimmoryError {
        nonisolated struct Message: Decodable { let message: String? }
        switch response.statusCode {
        case 401: return .notSignedIn
        case 403: return .forbidden
        case 404: return .notFound
        case 429: return .rateLimited
        default:
            let message = data.flatMap { try? JSONDecoder().decode(Message.self, from: $0) }?.message
            return .server(status: response.statusCode, message: message)
        }
    }

    private func makeRequest(_ path: String, query: [URLQueryItem] = [], accept: String = "application/json") -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }

    private func jsonRequest(_ path: String, method: String, body: some Encodable) throws -> URLRequest {
        var request = makeRequest(path)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        return request
    }

    private static func signed(_ request: URLRequest, with tokens: GrimmoryTokens) -> URLRequest {
        var request = request
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }
}
