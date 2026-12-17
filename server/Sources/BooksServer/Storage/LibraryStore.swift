import Foundation

/// Everything the server remembers: libraries, the scanned catalogue, users, sessions and reading positions.
actor LibraryStore {
    private let db: SQLiteConnection
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// The latest annotation save or pull time handed out; saves always stamp later than it.
    private var lastAnnotationStamp = Date.distantPast

    init(path: String) throws {
        db = try SQLiteConnection(path: path)
        try Self.migrate(db)
    }

    static func inMemory() throws -> LibraryStore { try LibraryStore(path: ":memory:") }

    private static func migrate(_ db: SQLiteConnection) throws {
        let version = try db.query("PRAGMA user_version").first?.int("user_version") ?? 0
        if version < 1 { try createVersion1(db) }
        if version < 2 { try createVersion2(db) }
    }

    private static func createVersion1(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.execute("""
            CREATE TABLE libraries (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, root TEXT NOT NULL UNIQUE)
            """)
            try db.execute("""
            CREATE TABLE books (
                id TEXT PRIMARY KEY,
                library_id TEXT NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
                relative_path TEXT NOT NULL,
                format TEXT NOT NULL,
                size_bytes INTEGER NOT NULL,
                file_modified REAL NOT NULL,
                metadata TEXT NOT NULL,
                sort_title TEXT NOT NULL,
                search_text TEXT NOT NULL,
                koreader_hash TEXT NOT NULL,
                added_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                UNIQUE (library_id, relative_path))
            """)
            try db.execute("CREATE INDEX books_koreader_hash ON books(koreader_hash)")
            try db.execute("CREATE INDEX books_sort_title ON books(sort_title)")
            try db.execute("CREATE INDEX books_added_at ON books(added_at)")
            try db.execute("""
            CREATE TABLE users (
                id TEXT PRIMARY KEY,
                username TEXT NOT NULL UNIQUE COLLATE NOCASE,
                password_hash TEXT NOT NULL,
                koreader_key_hash TEXT NOT NULL,
                is_admin INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL)
            """)
            try db.execute("""
            CREATE TABLE sessions (
                token_hash TEXT PRIMARY KEY,
                user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                device_name TEXT,
                created_at REAL NOT NULL,
                last_used_at REAL NOT NULL)
            """)
            try db.execute("""
            CREATE TABLE positions (
                user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                locator BLOB,
                progression REAL NOT NULL,
                completed INTEGER NOT NULL,
                device_id TEXT,
                device_name TEXT,
                modified REAL NOT NULL,
                PRIMARY KEY (user_id, book_id))
            """)
            try db.execute("CREATE INDEX positions_modified ON positions(user_id, modified)")
            try db.execute("""
            CREATE TABLE koreader_positions (
                user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                document TEXT NOT NULL,
                progress TEXT NOT NULL,
                percentage REAL NOT NULL,
                device TEXT NOT NULL,
                device_id TEXT NOT NULL,
                timestamp INTEGER NOT NULL,
                PRIMARY KEY (user_id, document))
            """)
            try db.execute("PRAGMA user_version = 1")
        }
    }

    /// Highlights and notes. Deleted ones stay as tombstones (no locator) so other devices learn of the delete.
    private static func createVersion2(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.execute("""
            CREATE TABLE annotations (
                user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                id TEXT NOT NULL,
                book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                locator BLOB,
                progression REAL NOT NULL DEFAULT 0,
                style TEXT,
                color TEXT,
                note TEXT,
                created REAL NOT NULL,
                modified REAL NOT NULL,
                deleted INTEGER NOT NULL DEFAULT 0,
                device_id TEXT,
                device_name TEXT,
                server_updated REAL NOT NULL,
                PRIMARY KEY (user_id, id))
            """)
            try db.execute("CREATE INDEX annotations_book ON annotations(user_id, book_id, progression)")
            try db.execute("CREATE INDEX annotations_server_updated ON annotations(user_id, server_updated)")
            try db.execute("PRAGMA user_version = 2")
        }
    }

    // MARK: Libraries

    func upsertLibrary(_ library: Library) throws {
        try db.execute("""
        INSERT INTO libraries (id, name, root) VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET name = excluded.name, root = excluded.root
        """, [library.id, library.name, library.root.path])
    }

    func libraries() throws -> [Library] {
        try db.query("SELECT * FROM libraries ORDER BY name").map {
            Library(id: $0.string("id")!, name: $0.string("name")!, root: URL(fileURLWithPath: $0.string("root")!))
        }
    }

    func library(id: String) throws -> Library? {
        try libraries().first { $0.id == id }
    }

    // MARK: Books

    func upsertBook(_ book: Book) throws {
        let metadata = String(decoding: try encoder.encode(book.metadata), as: UTF8.self)
        try db.execute("""
        INSERT INTO books (id, library_id, relative_path, format, size_bytes, file_modified, metadata,
                           sort_title, search_text, koreader_hash, added_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            library_id = excluded.library_id, relative_path = excluded.relative_path, format = excluded.format,
            size_bytes = excluded.size_bytes, file_modified = excluded.file_modified, metadata = excluded.metadata,
            sort_title = excluded.sort_title, search_text = excluded.search_text,
            koreader_hash = excluded.koreader_hash, updated_at = excluded.updated_at
        """, [book.id, book.libraryID, book.relativePath, book.format.rawValue, book.sizeBytes, book.fileModified,
              metadata, Self.sortKey(book.metadata.title), Self.searchText(book), book.koreaderHash,
              book.addedAt, book.updatedAt])
    }

    func deleteBook(id: String) throws {
        try db.execute("DELETE FROM books WHERE id = ?", [id])
    }

    func book(id: String) throws -> Book? {
        try db.query("SELECT * FROM books WHERE id = ?", [id]).first.flatMap(makeBook)
    }

    func book(koreaderHash: String) throws -> Book? {
        try db.query("SELECT * FROM books WHERE koreader_hash = ? LIMIT 1", [koreaderHash]).first.flatMap(makeBook)
    }

    func books(inLibrary libraryID: String) throws -> [Book] {
        try db.query("SELECT * FROM books WHERE library_id = ?", [libraryID]).compactMap(makeBook)
    }

    func books(matching query: BookQuery, for userID: String) throws -> BookPage {
        var conditions: [String] = []
        var parameters: [any SQLConvertible] = [userID]
        if let libraryID = query.libraryID {
            conditions.append("b.library_id = ?")
            parameters.append(libraryID)
        }
        if let search = query.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            for word in Self.normalize(search).split(separator: " ") {
                conditions.append("b.search_text LIKE ? ESCAPE '\\'")
                parameters.append("%" + Self.escapeLike(String(word)) + "%")
            }
        }
        if let author = query.author {
            conditions.append("EXISTS (SELECT 1 FROM json_each(b.metadata, '$.authors') a WHERE a.value = ?)")
            parameters.append(author)
        }
        if let series = query.series {
            conditions.append("json_extract(b.metadata, '$.series') = ?")
            parameters.append(series)
        }
        switch query.readStatus {
        case .unread?: conditions.append("(p.book_id IS NULL OR (p.completed = 0 AND p.progression <= 0))")
        case .inProgress?: conditions.append("(p.completed = 0 AND p.progression > 0)")
        case .read?: conditions.append("p.completed = 1")
        case nil: break
        }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let from = "FROM books b LEFT JOIN positions p ON p.book_id = b.id AND p.user_id = ? \(whereClause)"

        let direction = query.ascending ? "ASC" : "DESC"
        let order: String
        switch query.sort {
        case .title: order = "b.sort_title \(direction), b.id"
        case .added: order = "b.added_at \(direction), b.sort_title"
        case .lastRead: order = "p.modified IS NULL, p.modified \(direction), b.sort_title"
        case .seriesIndex:
            order = "json_extract(b.metadata, '$.seriesIndex') IS NULL, json_extract(b.metadata, '$.seriesIndex') \(direction), b.sort_title"
        }

        let size = min(max(query.size, 1), 500)
        let page = max(query.page, 0)
        let total = Int(try db.query("SELECT COUNT(*) AS n \(from)", parameters).first?.int("n") ?? 0)
        let rows = try db.query("""
        SELECT b.*, p.locator AS p_locator, p.progression AS p_progression, p.completed AS p_completed,
               p.device_id AS p_device_id, p.device_name AS p_device_name, p.modified AS p_modified
        \(from) ORDER BY \(order) LIMIT ? OFFSET ?
        """, parameters + [size, page * size])

        var books: [Book] = []
        var positions: [String: ReadingPosition] = [:]
        for row in rows {
            guard let book = makeBook(row) else { continue }
            books.append(book)
            if let modified = row.date("p_modified") {
                positions[book.id] = ReadingPosition(
                    bookID: book.id, userID: userID, locator: row.data("p_locator"),
                    progression: row.double("p_progression") ?? 0, completed: row.bool("p_completed"),
                    deviceID: row.string("p_device_id"), deviceName: row.string("p_device_name"), modified: modified)
            }
        }
        return BookPage(books: books, positions: positions, total: total, page: page, size: size)
    }

    /// Every author with their book count, sorted by name. `search` matches any part of the name.
    func authors(libraryID: String?, search: String?) throws -> [BookGroup] {
        try groups(libraryID: libraryID, search: search, sql: """
            SELECT a.value AS name, b.id AS id, json_extract(b.metadata, '$.seriesIndex') AS idx, b.sort_title AS sort_title
            FROM books b, json_each(b.metadata, '$.authors') a
            """)
    }

    /// Every series with its book count and first book, sorted by name.
    func series(libraryID: String?, search: String?) throws -> [BookGroup] {
        try groups(libraryID: libraryID, search: search, sql: """
            SELECT json_extract(b.metadata, '$.series') AS name, b.id AS id,
                   json_extract(b.metadata, '$.seriesIndex') AS idx, b.sort_title AS sort_title
            FROM books b WHERE json_extract(b.metadata, '$.series') IS NOT NULL
            """)
    }

    private func groups(libraryID: String?, search: String?, sql: String) throws -> [BookGroup] {
        var sql = sql
        var parameters: [any SQLConvertible] = []
        if let libraryID {
            sql += sql.contains(" WHERE ") ? " AND b.library_id = ?" : " WHERE b.library_id = ?"
            parameters.append(libraryID)
        }
        var grouped: [String: [(id: String, index: Double?, sortTitle: String)]] = [:]
        for row in try db.query(sql, parameters) {
            guard let name = row.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let id = row.string("id") else { continue }
            grouped[name, default: []].append((id, row.double("idx"), row.string("sort_title") ?? ""))
        }
        let words = search.map { Self.normalize($0).split(separator: " ").map(String.init) } ?? []
        return grouped.compactMap { name, books -> (key: String, group: BookGroup)? in
            let key = Self.normalize(name)
            guard words.allSatisfy({ key.contains($0) }) else { return nil }
            let first = books.min { lhs, rhs in
                switch (lhs.index, rhs.index) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.sortTitle < rhs.sortTitle
                }
            }!
            return (key, BookGroup(name: name, bookCount: books.count, coverBookID: first.id))
        }
        .sorted { $0.key != $1.key ? $0.key < $1.key : $0.group.name < $1.group.name }
        .map(\.group)
    }

    private func makeBook(_ row: SQLRow) -> Book? {
        guard let id = row.string("id"), let format = row.string("format").flatMap(BookFormat.init(rawValue:)),
              let metadataText = row.string("metadata"),
              let metadata = try? decoder.decode(BookMetadata.self, from: Data(metadataText.utf8)) else { return nil }
        return Book(id: id, libraryID: row.string("library_id") ?? "", relativePath: row.string("relative_path") ?? "",
                    format: format, sizeBytes: row.int("size_bytes") ?? 0,
                    fileModified: row.date("file_modified") ?? .distantPast, metadata: metadata,
                    koreaderHash: row.string("koreader_hash") ?? "", addedAt: row.date("added_at") ?? .distantPast,
                    updatedAt: row.date("updated_at") ?? .distantPast)
    }

    // MARK: Users and sessions

    @discardableResult
    func createUser(username: String, passwordHash: String, koreaderKeyHash: String, isAdmin: Bool) throws -> User {
        let user = User(id: UUID().uuidString.lowercased(), username: username, isAdmin: isAdmin)
        try db.execute("""
        INSERT INTO users (id, username, password_hash, koreader_key_hash, is_admin, created_at) VALUES (?, ?, ?, ?, ?, ?)
        """, [user.id, username, passwordHash, koreaderKeyHash, isAdmin, Date()])
        return user
    }

    func updatePassword(username: String, passwordHash: String, koreaderKeyHash: String) throws -> Bool {
        try db.execute("UPDATE users SET password_hash = ?, koreader_key_hash = ? WHERE username = ?",
                       [passwordHash, koreaderKeyHash, username])
        guard db.changes > 0 else { return false }
        try db.execute("DELETE FROM sessions WHERE user_id = (SELECT id FROM users WHERE username = ?)", [username])
        return true
    }

    struct Credentials: Sendable {
        let user: User
        let passwordHash: String
        let koreaderKeyHash: String
    }

    func credentials(username: String) throws -> Credentials? {
        guard let row = try db.query("SELECT * FROM users WHERE username = ?", [username]).first else { return nil }
        return Credentials(user: makeUser(row), passwordHash: row.string("password_hash") ?? "",
                           koreaderKeyHash: row.string("koreader_key_hash") ?? "")
    }

    func userCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM users").first?.int("n") ?? 0)
    }

    func createSession(tokenHash: String, userID: String, deviceName: String?) throws {
        let now = Date()
        try db.execute("INSERT INTO sessions (token_hash, user_id, device_name, created_at, last_used_at) VALUES (?, ?, ?, ?, ?)",
                       [tokenHash, userID, deviceName, now, now])
    }

    /// The session's user, refreshing its last-used time at most once an hour.
    func user(sessionTokenHash: String) throws -> User? {
        guard let row = try db.query("""
        SELECT u.*, s.last_used_at AS s_last_used FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?
        """, [sessionTokenHash]).first else { return nil }
        if Date().timeIntervalSince(row.date("s_last_used") ?? .distantPast) > 3600 {
            try db.execute("UPDATE sessions SET last_used_at = ? WHERE token_hash = ?", [Date(), sessionTokenHash])
        }
        return makeUser(row)
    }

    func deleteSession(tokenHash: String) throws {
        try db.execute("DELETE FROM sessions WHERE token_hash = ?", [tokenHash])
    }

    private func makeUser(_ row: SQLRow) -> User {
        User(id: row.string("id") ?? "", username: row.string("username") ?? "", isAdmin: row.bool("is_admin"))
    }

    // MARK: Reading positions

    func position(bookID: String, userID: String) throws -> ReadingPosition? {
        guard let row = try db.query("SELECT * FROM positions WHERE book_id = ? AND user_id = ?", [bookID, userID]).first
        else { return nil }
        return ReadingPosition(bookID: bookID, userID: userID, locator: row.data("locator"),
                               progression: row.double("progression") ?? 0, completed: row.bool("completed"),
                               deviceID: row.string("device_id"), deviceName: row.string("device_name"),
                               modified: row.date("modified") ?? .distantPast)
    }

    func savePosition(_ position: ReadingPosition) throws {
        try db.execute("""
        INSERT INTO positions (user_id, book_id, locator, progression, completed, device_id, device_name, modified)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(user_id, book_id) DO UPDATE SET
            locator = excluded.locator, progression = excluded.progression, completed = excluded.completed,
            device_id = excluded.device_id, device_name = excluded.device_name, modified = excluded.modified
        """, [position.userID, position.bookID, position.locator, position.progression, position.completed,
              position.deviceID, position.deviceName, position.modified])
    }

    func deletePosition(bookID: String, userID: String) throws {
        try db.execute("DELETE FROM positions WHERE book_id = ? AND user_id = ?", [bookID, userID])
    }

    // MARK: Annotations

    func annotation(id: String, userID: String) throws -> Annotation? {
        try db.query("SELECT * FROM annotations WHERE id = ? AND user_id = ?", [id, userID]).first.map(Self.annotation)
    }

    /// Annotations, a book's in reading order. With `since` (a server time from an earlier answer), everything
    /// the server received after it, tombstones included; without, only live ones.
    /// `serverTime` is the `since` for the next pull: anything saved after this call is newer than it.
    func annotations(bookID: String?, userID: String, since: Date?) throws -> (annotations: [Annotation], serverTime: Date) {
        let serverTime = max(Date(), lastAnnotationStamp)
        lastAnnotationStamp = serverTime
        var sql = "SELECT * FROM annotations WHERE user_id = ?"
        var values: [any SQLConvertible] = [userID]
        if let bookID {
            sql += " AND book_id = ?"
            values.append(bookID)
        }
        if let since {
            sql += " AND server_updated > ?"
            values.append(since)
        } else {
            sql += " AND deleted = 0"
        }
        sql += since != nil ? " ORDER BY server_updated" : bookID == nil ? " ORDER BY book_id, progression, created"
            : " ORDER BY progression, created"
        return (try db.query(sql, values).map(Self.annotation), serverTime)
    }

    /// Stores the annotation, stamped with the time the server received it, and returns what was stored.
    @discardableResult
    func saveAnnotation(_ annotation: Annotation) throws -> Annotation {
        var annotation = annotation
        annotation.serverUpdated = max(Date(), lastAnnotationStamp.addingTimeInterval(0.000_001))
        lastAnnotationStamp = annotation.serverUpdated
        try db.execute("""
        INSERT INTO annotations (user_id, id, book_id, locator, progression, style, color, note, created, modified,
                                 deleted, device_id, device_name, server_updated)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(user_id, id) DO UPDATE SET
            locator = excluded.locator, progression = excluded.progression, style = excluded.style,
            color = excluded.color, note = excluded.note, modified = excluded.modified, deleted = excluded.deleted,
            device_id = excluded.device_id, device_name = excluded.device_name,
            server_updated = excluded.server_updated
        """, [annotation.userID, annotation.id, annotation.bookID, annotation.locator, annotation.progression,
              annotation.style, annotation.color, annotation.note, annotation.created, annotation.modified,
              annotation.deleted, annotation.deviceID, annotation.deviceName, annotation.serverUpdated])
        return annotation
    }

    private static func annotation(_ row: SQLRow) -> Annotation {
        Annotation(id: row.string("id") ?? "", userID: row.string("user_id") ?? "", bookID: row.string("book_id") ?? "",
                   locator: row.data("locator"), progression: row.double("progression") ?? 0,
                   style: row.string("style"), color: row.string("color"), note: row.string("note"),
                   created: row.date("created") ?? .distantPast, modified: row.date("modified") ?? .distantPast,
                   deleted: row.bool("deleted"), deviceID: row.string("device_id"), deviceName: row.string("device_name"),
                   serverUpdated: row.date("server_updated") ?? .distantPast)
    }

    func koreaderPosition(document: String, userID: String) throws -> KOReaderPosition? {
        guard let row = try db.query("SELECT * FROM koreader_positions WHERE document = ? AND user_id = ?",
                                     [document, userID]).first else { return nil }
        return KOReaderPosition(document: document, progress: row.string("progress") ?? "",
                                percentage: row.double("percentage") ?? 0, device: row.string("device") ?? "",
                                deviceID: row.string("device_id") ?? "", timestamp: row.int("timestamp") ?? 0)
    }

    func saveKOReaderPosition(_ position: KOReaderPosition, userID: String) throws {
        try db.execute("""
        INSERT INTO koreader_positions (user_id, document, progress, percentage, device, device_id, timestamp)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(user_id, document) DO UPDATE SET
            progress = excluded.progress, percentage = excluded.percentage, device = excluded.device,
            device_id = excluded.device_id, timestamp = excluded.timestamp
        """, [userID, position.document, position.progress, position.percentage, position.device,
              position.deviceID, position.timestamp])
    }

    // MARK: Text keys

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func sortKey(_ title: String) -> String {
        let key = normalize(title)
        for article in ["the ", "a ", "an "] where key.hasPrefix(article) {
            return String(key.dropFirst(article.count))
        }
        return key
    }

    private static func searchText(_ book: Book) -> String {
        let metadata = book.metadata
        let parts = [metadata.title] + metadata.authors + [metadata.series ?? "", metadata.isbn ?? "", book.fileName]
        return " " + normalize(parts.joined(separator: " ")) + " "
    }

    private static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
