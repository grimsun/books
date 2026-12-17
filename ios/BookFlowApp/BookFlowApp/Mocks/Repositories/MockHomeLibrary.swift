import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An in-memory home library for previews and UI tests: the seed books as server books.
actor MockHomeLibrary: HomeLibrary {
    private var books: [RemoteBook]
    private var progressions: [String: ServerProgression] = [:]
    private var completed: Set<String> = []
    private var annotations: [String: (annotation: BookAnnotation, stamp: Int)] = [:]
    private var annotationClock = 0
    /// When set, listing and annotation calls fail with this error, to stand in for an unreachable server.
    private var failure: BooksServerError?

    @MainActor static func seeded() -> MockHomeLibrary { MockHomeLibrary(books: MockSeedData.books) }

    init(books: [Book]) {
        self.books = books.enumerated().map { index, book in
            let serverID = "mock-\(index)"
            let isPDF = index % 3 == 2
            let file = ServerBookInfo.File(rel: isPDF ? "original" : "epub", href: "/api/v1/books/\(serverID)/file",
                                           mediaType: isPDF ? "application/pdf" : "application/epub+zip")
            let server = ServerBookInfo(serverID: serverID, mediaProfile: isPDF ? .pdf : .epub, mediaType: file.mediaType,
                                        sizeBytes: 1_200_000, files: [file], language: "en", series: nil, seriesIndex: nil,
                                        addedAt: Date(timeIntervalSince1970: 1_790_000_000 - Double(index) * 86_400))
            let remote = Book(id: "server:" + serverID, title: book.title, subtitle: book.subtitle, authors: book.authors,
                              genres: book.genres, description: book.description, coverURL: book.coverURL,
                              pageCount: book.pageCount, publicationYear: book.publicationYear, isbn10: book.isbn10,
                              isbn13: book.isbn13, server: server)
            return RemoteBook(book: remote, progress: nil)
        }
    }

    nonisolated var isSignedIn: Bool { true }

    func libraries() async throws -> [ServerLibrary] { [ServerLibrary(id: "mock", name: "Books")] }

    func books(_ query: ServerBookQuery) async throws -> ServerPage<RemoteBook> {
        if let failure { throw failure }
        var matches = books.map(withProgress)
        if let author = query.author { matches = matches.filter { $0.book.authors.contains { $0.name == author } } }
        if let series = query.series { matches = matches.filter { $0.book.server?.series == series } }
        if let search = query.search?.lowercased(), !search.isEmpty {
            matches = matches.filter { $0.book.title.lowercased().contains(search) || $0.book.authorLine.lowercased().contains(search) }
        }
        switch query.readStatus {
        case .unread?: matches = matches.filter { $0.progress == nil }
        case .inProgress?: matches = matches.filter { $0.progress.map { !$0.completed } ?? false }
        case .read?: matches = matches.filter { $0.progress?.completed ?? false }
        case nil: break
        }
        switch query.sort {
        case .title: matches.sort { $0.book.title.localizedCompare($1.book.title) == .orderedAscending }
        case .added: matches.sort { ($0.book.server?.addedAt ?? .distantPast) > ($1.book.server?.addedAt ?? .distantPast) }
        case .lastRead: matches.sort { ($0.progress?.readDate ?? .distantPast) > ($1.progress?.readDate ?? .distantPast) }
        case .seriesIndex:
            matches.sort { ($0.book.server?.seriesIndex ?? .infinity) < ($1.book.server?.seriesIndex ?? .infinity) }
            if !query.ascending { matches.reverse() }
        }
        if !query.ascending, query.sort == .title { matches.reverse() }
        let start = min(query.page * query.size, matches.count)
        let slice = Array(matches[start..<min(start + query.size, matches.count)])
        let totalPages = query.size > 0 ? (matches.count + query.size - 1) / query.size : 0
        return ServerPage(items: slice, page: query.page, totalItems: matches.count, totalPages: totalPages,
                          isLast: start + query.size >= matches.count)
    }

    func book(serverID: String) async throws -> RemoteBook {
        guard let book = books.first(where: { $0.serverID == serverID }) else { throw BooksServerError.notFound }
        return withProgress(book)
    }

    func authors(search: String?) async throws -> [ServerBookGroup] {
        groups(search: search) { $0.book.authors.map(\.name) }
    }

    func series(search: String?) async throws -> [ServerBookGroup] {
        groups(search: search) { $0.book.server?.series.map { [$0] } ?? [] }
    }

    private func groups(search: String?, names: (RemoteBook) -> [String]) -> [ServerBookGroup] {
        var grouped: [String: [RemoteBook]] = [:]
        for book in books { for name in names(book) { grouped[name, default: []].append(book) } }
        let needle = search?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return grouped
            .filter { needle.isEmpty || $0.key.lowercased().contains(needle) }
            .map { ServerBookGroup(name: $0.key, bookCount: $0.value.count, coverURL: $0.value.first?.book.coverURL) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    func progression(serverID: String) async throws -> ServerProgression? { progressions[serverID] }

    func saveProgression(serverID: String, locatorJSON: String, modified: Date) async throws {
        if let existing = progressions[serverID], existing.modified > modified { throw BooksServerError.newerProgressionOnServer }
        let locator = (try? JSONSerialization.jsonObject(with: Data(locatorJSON.utf8))) as? [String: Any]
        let total = ((locator?["locations"] as? [String: Any])?["totalProgression"] as? NSNumber)?.doubleValue
        progressions[serverID] = ServerProgression(modified: modified, deviceID: "mock", deviceName: "Preview",
                                                   locatorJSON: locatorJSON, totalProgression: total)
    }

    func setCompleted(serverID: String, _ isCompleted: Bool) async throws {
        if isCompleted { completed.insert(serverID) } else {
            completed.remove(serverID)
            progressions[serverID] = nil
        }
    }

    func request(for file: ServerBookInfo.File) async throws -> URLRequest {
        URLRequest(url: URL(string: "http://mock.invalid" + file.href)!)
    }

    func download(_ file: ServerBookInfo.File, to destination: URL) async throws {
        throw BooksServerError.unreachable
    }

    func annotationChanges(since: String?) async throws -> ServerAnnotationChanges {
        if let failure { throw failure }
        let sinceStamp = since.flatMap { Int($0) }
        let changes = annotations.values
            .filter { entry in sinceStamp.map { entry.stamp > $0 } ?? !entry.annotation.deleted }
            .sorted { $0.stamp < $1.stamp }
            .map(\.annotation)
        return ServerAnnotationChanges(annotations: changes, serverTime: String(annotationClock))
    }

    func pushAnnotation(_ annotation: BookAnnotation) async throws -> AnnotationPushResult {
        if let failure { throw failure }
        guard let serverID = annotation.serverBookID, books.contains(where: { $0.serverID == serverID }) else {
            throw BooksServerError.notFound
        }
        if let existing = annotations[annotation.id]?.annotation,
           existing.modified.timeIntervalSince(annotation.modified) > 0.001 {
            return .newerOnServer(existing)
        }
        if annotation.deleted, annotations[annotation.id] == nil { return .saved(annotation) }
        annotationClock += 1
        annotations[annotation.id] = (annotation, annotationClock)
        return .saved(annotation)
    }

    /// Makes book listing and annotation calls fail with `error` (nil to recover).
    func simulateFailure(_ error: BooksServerError?) { failure = error }

    private func withProgress(_ book: RemoteBook) -> RemoteBook {
        let id = book.serverID
        if completed.contains(id) {
            return RemoteBook(book: book.book, progress: ServerReadProgress(completed: true, totalProgression: 1, readDate: Date(),
                                                                         deviceId: nil, deviceName: nil))
        }
        guard let progression = progressions[id] else { return book }
        return RemoteBook(book: book.book, progress: ServerReadProgress(
            completed: false, totalProgression: progression.totalProgression ?? 0, readDate: progression.modified,
            deviceId: progression.deviceID, deviceName: progression.deviceName))
    }
}
