import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the screens need from the home library. `BooksServerClient` is the real one;
/// `MockHomeLibrary` serves previews and UI tests.
nonisolated protocol HomeLibrary: Sendable {
    var isSignedIn: Bool { get }
    func libraries() async throws -> [ServerLibrary]
    func books(_ query: ServerBookQuery) async throws -> ServerPage<RemoteBook>
    func book(serverID: String) async throws -> RemoteBook
    /// Authors, sorted by name; `search` matches any part of the name.
    func authors(search: String?) async throws -> [ServerBookGroup]
    /// Series, sorted by name.
    func series(search: String?) async throws -> [ServerBookGroup]
    /// Nil when this book has no saved position yet.
    func progression(serverID: String) async throws -> ServerProgression?
    /// Throws `.newerProgressionOnServer` when another device saved a later position.
    func saveProgression(serverID: String, locatorJSON: String, modified: Date) async throws
    func setCompleted(serverID: String, _ completed: Bool) async throws
    /// A signed request for a book file, for a download the UI manages itself.
    func request(for file: ServerBookInfo.File) async throws -> URLRequest
    /// Downloads a book file to `destination`, replacing an older copy.
    func download(_ file: ServerBookInfo.File, to destination: URL) async throws
    /// Annotations on every book changed after `since` (an earlier answer's `serverTime`), deletions included;
    /// every live annotation when `since` is nil.
    func annotationChanges(since: String?) async throws -> ServerAnnotationChanges
    /// Creates or replaces a live annotation, or deletes one marked `deleted`.
    func pushAnnotation(_ annotation: BookAnnotation) async throws -> AnnotationPushResult
}

/// Talks to the books server in `server/`. Sign in once with a password; the server returns a session
/// token, sent as `X-Auth-Token` from then on. A 401 means the session ended: sign in again.
actor BooksServerClient: HomeLibrary {
    nonisolated let baseURL: URL
    nonisolated let deviceID: String
    nonisolated let deviceName: String
    private let sessionStore: any BooksServerSessionStore
    private let urlSession: URLSession

    init(baseURL: URL, sessionStore: any BooksServerSessionStore, deviceID: String, deviceName: String,
         urlSession: URLSession = .shared) {
        self.baseURL = baseURL
        self.sessionStore = sessionStore
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.urlSession = urlSession
        if let session = sessionStore.load(), session.baseURL == baseURL {
            CoverRequestHeaders.shared.set(["X-Auth-Token": session.token], for: baseURL)
        }
    }

    nonisolated var isSignedIn: Bool { currentToken != nil }

    private nonisolated var currentToken: String? {
        guard let session = sessionStore.load(), session.baseURL == baseURL else { return nil }
        return session.token
    }

    /// Accepts "192.168.1.57:7080", "books.mainframe.lan" or a full URL; assumes http and port 7080.
    static func serverURL(from text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "http://" + value }
        guard var components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty else { return nil }
        if components.port == nil, scheme == "http" { components.port = 7080 }
        if components.path.hasSuffix("/") { components.path.removeLast() }
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Checks that a server answers, without signing in. For the Settings screen.
    static func health(of baseURL: URL, urlSession: URLSession = .shared) async throws -> ServerHealth {
        var request = URLRequest(url: baseURL.appendingPathComponent("healthz"))
        request.timeoutInterval = 5
        let (data, response) = try await transport { try await urlSession.data(for: request) }
        guard response.statusCode == 200, let health = try? ServerJSON.decoder.decode(ServerHealth.self, from: data) else {
            throw BooksServerError.invalidResponse
        }
        return health
    }

    // MARK: Session

    @discardableResult
    func signIn(username: String, password: String) async throws -> ServerUser {
        nonisolated struct Body: Encodable { let deviceName: String }
        nonisolated struct Reply: Decodable { let token: String; let user: ServerUser }
        var request = makeRequest("api/v1/sessions", method: "POST")
        request.setValue("Basic " + Data("\(username):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(deviceName: deviceName))
        let (data, response) = try await Self.transport { try await self.urlSession.data(for: request) }
        switch response.statusCode {
        case 200:
            guard let reply = try? ServerJSON.decoder.decode(Reply.self, from: data) else { throw BooksServerError.invalidResponse }
            sessionStore.save(BooksServerSession(baseURL: baseURL, username: reply.user.username, token: reply.token))
            CoverRequestHeaders.shared.set(["X-Auth-Token": reply.token], for: baseURL)
            return reply.user
        case 401: throw BooksServerError.invalidCredentials
        default: throw Self.error(for: response, data: data)
        }
    }

    /// Ends the session on the server (best effort) and forgets it here.
    func signOut() async {
        if currentToken != nil {
            _ = try? await authorized(makeRequest("api/v1/sessions/current", method: "DELETE"))
        }
        forgetSession()
    }

    func currentUser() async throws -> ServerUser {
        try await get("api/v2/users/me")
    }

    // MARK: HomeLibrary

    func libraries() async throws -> [ServerLibrary] {
        try await get("api/v1/libraries")
    }

    func books(_ query: ServerBookQuery) async throws -> ServerPage<RemoteBook> {
        let page: ServerPageDTO<ServerBookDTO> = try await get("api/v1/books", query: query.queryItems)
        return ServerPage(items: page.content.map { $0.remoteBook(baseURL: baseURL) }, page: page.number,
                          totalItems: page.totalElements, totalPages: page.totalPages, isLast: page.last)
    }

    func book(serverID: String) async throws -> RemoteBook {
        let dto: ServerBookDTO = try await get("api/v1/books/\(Self.pathComponent(serverID))")
        return dto.remoteBook(baseURL: baseURL)
    }

    func authors(search: String?) async throws -> [ServerBookGroup] {
        try await groups("api/v1/authors", search: search)
    }

    func series(search: String?) async throws -> [ServerBookGroup] {
        try await groups("api/v1/series", search: search)
    }

    private func groups(_ path: String, search: String?) async throws -> [ServerBookGroup] {
        let trimmed = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dtos: [ServerBookGroupDTO] = try await get(path, query: trimmed.isEmpty ? [] : [URLQueryItem(name: "search", value: trimmed)])
        return dtos.map { $0.group(baseURL: baseURL) }
    }

    func progression(serverID: String) async throws -> ServerProgression? {
        let request = makeRequest("api/v1/books/\(Self.pathComponent(serverID))/progression")
        let (data, response) = try await authorized(request, accepting: [200, 404])
        guard response.statusCode == 200 else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let locator = object["locator"] as? [String: Any],
              let locatorData = try? JSONSerialization.data(withJSONObject: locator, options: [.sortedKeys]) else {
            throw BooksServerError.invalidResponse
        }
        let device = object["device"] as? [String: Any]
        let locations = locator["locations"] as? [String: Any]
        return ServerProgression(
            modified: (object["modified"] as? String).flatMap(ServerJSON.parseDate) ?? .distantPast,
            deviceID: device?["id"] as? String, deviceName: device?["name"] as? String,
            locatorJSON: String(decoding: locatorData, as: UTF8.self),
            totalProgression: (locations?["totalProgression"] as? NSNumber)?.doubleValue)
    }

    func saveProgression(serverID: String, locatorJSON: String, modified: Date) async throws {
        guard let locator = try? JSONSerialization.jsonObject(with: Data(locatorJSON.utf8)) as? [String: Any],
              locator["href"] is String else { throw BooksServerError.invalidLocator }
        let body: [String: Any] = [
            "modified": modified.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            "device": ["id": deviceID, "name": deviceName],
            "locator": locator,
        ]
        var request = makeRequest("api/v1/books/\(Self.pathComponent(serverID))/progression", method: "PUT")
        request.setValue("application/vnd.readium.progression+json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await authorized(request, accepting: [200, 204, 409])
        if response.statusCode == 409 { throw BooksServerError.newerProgressionOnServer }
    }

    func setCompleted(serverID: String, _ completed: Bool) async throws {
        var request = makeRequest("api/v1/books/\(Self.pathComponent(serverID))/read-progress", method: "PATCH")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"completed":\#(completed)}"#.utf8)
        _ = try await authorized(request)
    }

    func request(for file: ServerBookInfo.File) throws -> URLRequest {
        guard let token = currentToken else { throw BooksServerError.notSignedIn }
        guard let url = URL(string: file.href, relativeTo: baseURL)?.absoluteURL else { throw BooksServerError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "X-Auth-Token")
        return request
    }

    func download(_ file: ServerBookInfo.File, to destination: URL) async throws {
        let request = try request(for: file)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if canImport(FoundationNetworking)
        let (data, _) = try await authorized(request)
        try data.write(to: destination, options: .atomic)
        #else
        let (temporary, response) = try await Self.transport { try await self.urlSession.download(for: request) }
        guard response.statusCode == 200 else {
            try? fileManager.removeItem(at: temporary)
            if response.statusCode == 401 { forgetSession() }
            throw Self.error(for: response, data: nil)
        }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: temporary, to: destination)
        #endif
    }

    // MARK: Annotations

    func annotationChanges(since: String?) async throws -> ServerAnnotationChanges {
        let query = since.map { [URLQueryItem(name: "since", value: $0)] } ?? []
        let (data, _) = try await authorized(makeRequest("api/v1/annotations", query: query))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["annotations"] as? [[String: Any]],
              let serverTime = object["serverTime"] as? String else { throw BooksServerError.invalidResponse }
        return ServerAnnotationChanges(annotations: items.compactMap(Self.annotation), serverTime: serverTime)
    }

    func pushAnnotation(_ annotation: BookAnnotation) async throws -> AnnotationPushResult {
        guard let serverID = annotation.serverBookID else { throw BooksServerError.notFound }
        let path = "api/v1/books/\(Self.pathComponent(serverID))/annotations/\(Self.pathComponent(annotation.id))"
        let modified = annotation.modified.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        var request: URLRequest
        if annotation.deleted {
            request = makeRequest(path, method: "DELETE", query: [URLQueryItem(name: "modified", value: modified)])
        } else {
            guard let locatorJSON = annotation.locatorJSON,
                  let locator = try? JSONSerialization.jsonObject(with: Data(locatorJSON.utf8)) as? [String: Any],
                  locator["href"] is String else { throw BooksServerError.invalidLocator }
            var body: [String: Any] = [
                "locator": locator,
                "style": annotation.style.rawValue,
                "color": annotation.color.rawValue,
                "created": annotation.created.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                "modified": modified,
                "device": ["id": deviceID, "name": deviceName],
            ]
            if let note = annotation.note { body["note"] = note }
            request = makeRequest(path, method: "PUT")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await authorized(request, accepting: [200, 204, 409])
        switch response.statusCode {
        case 409:
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newer = Self.annotation(object) else { throw BooksServerError.invalidResponse }
            return .newerOnServer(newer)
        case 200:
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let saved = Self.annotation(object) else { throw BooksServerError.invalidResponse }
            return .saved(saved)
        default:
            return .saved(annotation)
        }
    }

    /// The book's highlights and notes as Markdown, for a share sheet. Synced annotations only.
    func highlightsMarkdown(serverID: String) async throws -> String {
        let (data, _) = try await authorized(makeRequest("api/v1/books/\(Self.pathComponent(serverID))/annotations/export.md"))
        return String(decoding: data, as: UTF8.self)
    }

    private static func annotation(_ object: [String: Any]) -> BookAnnotation? {
        guard let id = object["id"] as? String, let bookID = object["bookId"] as? String,
              let created = (object["created"] as? String).flatMap(ServerJSON.parseDate),
              let modified = (object["modified"] as? String).flatMap(ServerJSON.parseDate) else { return nil }
        let locatorJSON = (object["locator"] as? [String: Any]).flatMap {
            try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])
        }.map { String(decoding: $0, as: UTF8.self) }
        let deleted = object["deleted"] as? Bool ?? false
        guard deleted || locatorJSON != nil else { return nil }
        var annotation = BookAnnotation(
            id: id, bookID: "server:" + bookID, locatorJSON: locatorJSON ?? "",
            style: (object["style"] as? String).flatMap(BookAnnotation.Style.init(rawValue:)) ?? .highlight,
            color: (object["color"] as? String).flatMap(BookAnnotation.Color.init(rawValue:)) ?? .yellow,
            note: object["note"] as? String, created: created, modified: modified, deleted: deleted,
            deviceName: (object["device"] as? [String: Any])?["name"] as? String)
        if deleted { annotation.locatorJSON = nil }
        return annotation
    }

    // MARK: Plumbing

    private func get<Value: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Value {
        let (data, _) = try await authorized(makeRequest(path, query: query))
        do {
            return try ServerJSON.decoder.decode(Value.self, from: data)
        } catch {
            throw BooksServerError.invalidResponse
        }
    }

    private func authorized(_ request: URLRequest, accepting statuses: Set<Int> = Set(200..<300)) async throws -> (Data, HTTPURLResponse) {
        guard let token = currentToken else { throw BooksServerError.notSignedIn }
        var request = request
        request.setValue(token, forHTTPHeaderField: "X-Auth-Token")
        let (data, response) = try await Self.transport { try await self.urlSession.data(for: request) }
        if response.statusCode == 401 {
            forgetSession()
            throw BooksServerError.notSignedIn
        }
        guard statuses.contains(response.statusCode) else { throw Self.error(for: response, data: data) }
        return (data, response)
    }

    private func forgetSession() {
        sessionStore.save(nil)
        CoverRequestHeaders.shared.set(nil, for: baseURL)
    }

    private static func transport<Payload>(_ body: () async throws -> (Payload, URLResponse)) async throws -> (Payload, HTTPURLResponse) {
        let result: (Payload, URLResponse)
        do {
            result = try await body()
        } catch let error as URLError where error.code != .cancelled {
            throw BooksServerError.unreachable
        }
        guard let response = result.1 as? HTTPURLResponse else { throw BooksServerError.invalidResponse }
        return (result.0, response)
    }

    private static func error(for response: HTTPURLResponse, data: Data?) -> BooksServerError {
        nonisolated struct Reply: Decodable {
            nonisolated struct Detail: Decodable { let message: String? }
            let error: Detail?
        }
        switch response.statusCode {
        case 401: return .notSignedIn
        case 403: return .forbidden
        case 404: return .notFound
        default:
            let message = data.flatMap { try? JSONDecoder().decode(Reply.self, from: $0) }?.error?.message
            return .server(status: response.statusCode, message: message)
        }
    }

    private func makeRequest(_ path: String, method: String = "GET", query: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func pathComponent(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    }
}

nonisolated enum ServerJSON {
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            return date
        }
        return decoder
    }

    static func parseDate(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
