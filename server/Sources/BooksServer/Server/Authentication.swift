import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdBcrypt

struct BooksContext: RequestContext {
    var coreContext: CoreRequestContextStorage
    var user: User?

    init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
    }

    var requestDecoder: JSONDecoder { ServerJSON.decoder() }
    var responseEncoder: JSONEncoder { ServerJSON.encoder() }

    func requireUser() throws -> User {
        guard let user else { throw HTTPError(.unauthorized) }
        return user
    }
}

extension HTTPField.Name {
    static let authToken = HTTPField.Name("X-Auth-Token")!
    static let koreaderUser = HTTPField.Name("x-auth-user")!
    static let koreaderKey = HTTPField.Name("x-auth-key")!
}

/// Checks credentials. bcrypt is slow on purpose, so a verified Basic header is remembered for a few
/// minutes (by its SHA-256) instead of being re-hashed for every cover in a grid.
actor Authenticator {
    let store: LibraryStore
    private var verified: [String: (user: User, expires: Date)] = [:]
    private let cacheLifetime: TimeInterval = 300
    static let bcryptCost: UInt8 = 10

    init(store: LibraryStore) { self.store = store }

    static func hashPassword(_ password: String) -> (password: String, koreaderKey: String) {
        (Bcrypt.hash(password, cost: bcryptCost), Bcrypt.hash(KOReaderHash.userKey(forPassword: password), cost: bcryptCost))
    }

    func user(username: String, password: String) async throws -> User? {
        let cacheKey = Self.digest("basic\u{0}" + username + "\u{0}" + password)
        if let cached = verified[cacheKey], cached.expires > Date() { return cached.user }
        guard let credentials = try await store.credentials(username: username) else {
            _ = Bcrypt.verify(password, hash: Self.dummyHash)  // same cost for unknown users
            return nil
        }
        guard Bcrypt.verify(password, hash: credentials.passwordHash) else { return nil }
        remember(cacheKey, credentials.user)
        return credentials.user
    }

    /// KOReader sends the username and `md5(password)`.
    func user(koreaderUser username: String, key: String) async throws -> User? {
        let cacheKey = Self.digest("koreader\u{0}" + username + "\u{0}" + key.lowercased())
        if let cached = verified[cacheKey], cached.expires > Date() { return cached.user }
        guard let credentials = try await store.credentials(username: username),
              Bcrypt.verify(key.lowercased(), hash: credentials.koreaderKeyHash) else { return nil }
        remember(cacheKey, credentials.user)
        return credentials.user
    }

    func user(sessionToken token: String) async throws -> User? {
        try await store.user(sessionTokenHash: Self.digest(token))
    }

    func createSession(for user: User, deviceName: String?) async throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try await store.createSession(tokenHash: Self.digest(token), userID: user.id, deviceName: deviceName)
        return token
    }

    func deleteSession(token: String) async throws {
        try await store.deleteSession(tokenHash: Self.digest(token))
    }

    func forgetCachedCredentials() { verified.removeAll() }

    private func remember(_ key: String, _ user: User) {
        if verified.count > 1_000 { verified = verified.filter { $0.value.expires > Date() } }
        verified[key] = (user, Date().addingTimeInterval(cacheLifetime))
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let dummyHash = Bcrypt.hash("not a real password", cost: bcryptCost)

    /// Parses `Authorization: Basic …`.
    static func basicCredentials(_ header: String?) -> (username: String, password: String)? {
        guard let header, header.lowercased().hasPrefix("basic "),
              let data = Data(base64Encoded: String(header.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
              let decoded = String(data: data, encoding: .utf8), let colon = decoded.firstIndex(of: ":") else { return nil }
        return (String(decoded[..<colon]), String(decoded[decoded.index(after: colon)...]))
    }

    static func bearerToken(_ request: Request) -> String? {
        if let token = request.headers[.authToken], !token.isEmpty { return token }
        if let header = request.headers[.authorization], header.lowercased().hasPrefix("bearer ") {
            return String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}

/// Signs the request in from a session token or HTTP Basic, and rejects requests without a user.
struct RequireUser: RouterMiddleware {
    typealias Context = BooksContext
    let authenticator: Authenticator

    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        var context = context
        if let token = Authenticator.bearerToken(request) {
            context.user = try await authenticator.user(sessionToken: token)
            // An app with a stale token signs in again; it shouldn't get a password prompt.
            guard context.user != nil else { throw HTTPError(.unauthorized, message: "Session expired") }
        } else if let basic = Authenticator.basicCredentials(request.headers[.authorization]) {
            context.user = try await authenticator.user(username: basic.username, password: basic.password)
        }
        guard context.user != nil else {
            // OPDS readers only offer a login form when challenged.
            throw HTTPError(.unauthorized, headers: [.wwwAuthenticate: "Basic realm=\"Books\", charset=\"UTF-8\""])
        }
        return try await next(request, context)
    }
}
