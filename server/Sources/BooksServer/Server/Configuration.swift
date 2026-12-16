import Foundation

public struct ServerConfiguration: Sendable {
    public struct LibraryFolder: Sendable, Equatable {
        public var name: String
        public var path: String

        public init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    public var host = "0.0.0.0"
    public var port = 7080
    /// Where the database and caches live. Must be writable; library folders need not be.
    public var dataDirectory: URL
    public var libraries: [LibraryFolder]
    /// How often to rescan libraries. Zero disables periodic scans.
    public var scanInterval: Duration = .seconds(15 * 60)

    public init(dataDirectory: URL, libraries: [LibraryFolder]) {
        self.dataDirectory = dataDirectory
        self.libraries = libraries
    }

    /// Reads `BOOKS_DATA`, `BOOKS_LIBRARIES` ("Name=/path;Other=/path" or just "/path"), `BOOKS_HOST`,
    /// `BOOKS_PORT` and `BOOKS_SCAN_MINUTES`.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> ServerConfiguration {
        let data = URL(fileURLWithPath: environment["BOOKS_DATA"] ?? "./data")
        let libraries = (environment["BOOKS_LIBRARIES"] ?? "").split(separator: ";").compactMap { entry -> LibraryFolder? in
            let text = entry.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            if let equals = text.firstIndex(of: "="), !text[..<equals].contains("/") {
                return LibraryFolder(name: String(text[..<equals]), path: String(text[text.index(after: equals)...]))
            }
            return LibraryFolder(name: URL(fileURLWithPath: text).lastPathComponent, path: text)
        }
        var configuration = ServerConfiguration(dataDirectory: data, libraries: libraries)
        if let host = environment["BOOKS_HOST"] { configuration.host = host }
        if let port = environment["BOOKS_PORT"].flatMap(Int.init) { configuration.port = port }
        if let minutes = environment["BOOKS_SCAN_MINUTES"].flatMap(Int.init) { configuration.scanInterval = .seconds(minutes * 60) }
        return configuration
    }

    var databasePath: String { dataDirectory.appendingPathComponent("books.sqlite").path }
    var coverCache: URL { dataDirectory.appendingPathComponent("cache/covers", isDirectory: true) }
    var epubCache: URL { dataDirectory.appendingPathComponent("cache/epub", isDirectory: true) }
}

public let serverVersion = "0.1.0"
