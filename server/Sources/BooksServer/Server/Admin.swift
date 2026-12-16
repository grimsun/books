import Foundation

/// Command-line administration: users and one-off scans.
public enum BooksAdmin {
    public enum AdminError: Error, CustomStringConvertible {
        case userExists(String)
        case noSuchUser(String)
        case weakPassword

        public var description: String {
            switch self {
            case let .userExists(name): return "User \(name) already exists"
            case let .noSuchUser(name): return "No user named \(name)"
            case .weakPassword: return "Use a password of at least 8 characters"
            }
        }
    }

    public static func addUser(_ username: String, password: String, isAdmin: Bool, configuration: ServerConfiguration) async throws {
        guard password.count >= 8 else { throw AdminError.weakPassword }
        let store = try openStore(configuration)
        guard try await store.credentials(username: username) == nil else { throw AdminError.userExists(username) }
        let hashes = Authenticator.hashPassword(password)
        try await store.createUser(username: username, passwordHash: hashes.password, koreaderKeyHash: hashes.koreaderKey,
                                   isAdmin: isAdmin)
    }

    /// Also signs the user out everywhere.
    public static func setPassword(_ username: String, password: String, configuration: ServerConfiguration) async throws {
        guard password.count >= 8 else { throw AdminError.weakPassword }
        let hashes = Authenticator.hashPassword(password)
        guard try await openStore(configuration).updatePassword(username: username, passwordHash: hashes.password,
                                                                koreaderKeyHash: hashes.koreaderKey) else {
            throw AdminError.noSuchUser(username)
        }
    }

    /// Scans every configured library once and describes the result.
    public static func scan(configuration: ServerConfiguration) async throws -> [String] {
        let (_, services) = try await BooksApplication.makeRouter(configuration: configuration, logger: .init(label: "books"))
        var lines: [String] = []
        for library in try await services.store.libraries() {
            let report = try await services.scanner.scan(library)
            lines.append("\(library.name): \(report.added) added, \(report.updated) updated, \(report.moved) moved, "
                         + "\(report.removed) removed, \(report.unchanged) unchanged"
                         + (report.failed.isEmpty ? "" : ", failed: " + report.failed.joined(separator: ", "))
                         + (report.skippedRemovals ? " (library unavailable, nothing removed)" : ""))
        }
        return lines
    }

    private static func openStore(_ configuration: ServerConfiguration) throws -> LibraryStore {
        try FileManager.default.createDirectory(at: configuration.dataDirectory, withIntermediateDirectories: true)
        return try LibraryStore(path: configuration.databasePath)
    }
}
