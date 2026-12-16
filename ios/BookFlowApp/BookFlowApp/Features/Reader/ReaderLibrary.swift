import Foundation
import Observation
import ReadiumShared
import ReadiumStreamer
import UIKit

/// A book file on this device that the reader can open.
nonisolated struct ReadableBook: Identifiable, Codable, Hashable, Sendable {
    enum Format: String, Codable, Sendable {
        case epub, pdf
    }

    /// The file name inside the books folder; stable while the file stays put.
    let id: String
    var title: String
    var author: String
    let format: Format
    var addedAt: Date
    var lastOpenedAt: Date?
    /// Readium `Locator` JSON for the last read position: the same shape OPDS Progression stores.
    var locatorJSON: String?
    /// 0...1 through the whole book, cached from the last locator for list display.
    var totalProgression: Double?

    static func format(for url: URL) -> Format? {
        Format(rawValue: url.pathExtension.lowercased())
    }
}

/// Books in the app's Documents folder, which is also visible in the Files app and Finder,
/// so books can be dropped in from a Mac. Titles, covers and reading positions are cached in
/// Application Support.
///
/// This is the reader's local store until the server client lands; the server sync can write
/// `locatorJSON` through `savePosition` and read it back for its own `PUT /progression`.
@Observable
@MainActor
final class ReaderLibrary {
    private(set) var books: [ReadableBook] = []
    private(set) var isScanning = false
    var importError: String?

    @ObservationIgnored let booksFolder: URL
    @ObservationIgnored private let metadataFolder: URL
    @ObservationIgnored private var indexURL: URL { metadataFolder.appendingPathComponent("books.json") }

    init(booksFolder: URL, metadataFolder: URL) {
        self.booksFolder = booksFolder
        self.metadataFolder = metadataFolder
        try? FileManager.default.createDirectory(at: booksFolder, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: metadataFolder.appendingPathComponent("Covers"), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: metadataFolder.appendingPathComponent("books.json")),
           let saved = try? JSONDecoder().decode([ReadableBook].self, from: data) {
            books = saved
        }
    }

    static func app() -> ReaderLibrary {
        let fileManager = FileManager.default
        #if DEBUG
        if ProcessInfo.processInfo.environment["BOOKFLOW_UI_TESTING"] == "1" {
            let root = fileManager.temporaryDirectory.appendingPathComponent("BookflowUITests/Reader")
            if ProcessInfo.processInfo.environment["BOOKFLOW_RESET_TEST_DATA"] == "1" {
                try? fileManager.removeItem(at: root)
            }
            let library = ReaderLibrary(booksFolder: root.appendingPathComponent("Books"),
                                        metadataFolder: root.appendingPathComponent("Metadata"))
            library.copyBundledSamples()
            return library
        }
        #endif
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ReaderLibrary(booksFolder: documents, metadataFolder: support.appendingPathComponent("Bookflow/Reader"))
    }

    var recentBooks: [ReadableBook] {
        books.sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
    }

    func fileURL(for book: ReadableBook) -> URL {
        booksFolder.appendingPathComponent(book.id)
    }

    func coverURL(for book: ReadableBook) -> URL {
        metadataFolder.appendingPathComponent("Covers").appendingPathComponent(book.id + ".jpg")
    }

    func book(id: String) -> ReadableBook? {
        books.first { $0.id == id }
    }

    // MARK: Scanning and importing

    /// Picks up files added or removed outside the app (Files, Finder) and reads new books' metadata.
    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        let urls = (try? FileManager.default.contentsOfDirectory(at: booksFolder, includingPropertiesForKeys: [.creationDateKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        let present = urls.filter { ReadableBook.format(for: $0) != nil }
        let presentNames = Set(present.map(\.lastPathComponent))
        var changed = false

        let removed = books.filter { !presentNames.contains($0.id) }
        if !removed.isEmpty {
            books.removeAll { !presentNames.contains($0.id) }
            changed = true
        }

        let known = Set(books.map(\.id))
        for url in present where !known.contains(url.lastPathComponent) {
            books.append(await readMetadata(of: url))
            changed = true
        }
        if changed { persist() }
    }

    /// Copies files picked in the document picker into the books folder.
    func importFiles(_ urls: [URL]) async {
        var failures: [String] = []
        for url in urls {
            guard ReadableBook.format(for: url) != nil else {
                failures.append("\(url.lastPathComponent) isn't an EPUB or PDF.")
                continue
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let destination = uniqueDestination(for: url.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        importError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        await refresh()
    }

    func delete(_ book: ReadableBook) {
        try? FileManager.default.removeItem(at: fileURL(for: book))
        try? FileManager.default.removeItem(at: coverURL(for: book))
        books.removeAll { $0.id == book.id }
        persist()
    }

    // MARK: Reading position

    func savePosition(bookID: String, locatorJSON: String, totalProgression: Double?) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].locatorJSON = locatorJSON
        if let totalProgression { books[index].totalProgression = totalProgression }
        persist()
    }

    func markOpened(bookID: String) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].lastOpenedAt = Date()
        persist()
    }

    // MARK: Private

    private func uniqueDestination(for name: String) -> URL {
        var candidate = booksFolder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = booksFolder.appendingPathComponent("\(base) \(counter).\(ext)")
            counter += 1
        }
        return candidate
    }

    private func readMetadata(of url: URL) async -> ReadableBook {
        let format = ReadableBook.format(for: url) ?? .pdf
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        var book = ReadableBook(id: url.lastPathComponent, title: fallbackTitle, author: "", format: format,
                                addedAt: Date(), lastOpenedAt: nil, locatorJSON: nil, totalProgression: nil)
        guard let publication = try? await ReadiumOpener.shared.open(url) else { return book }
        if let title = publication.metadata.title, !title.isEmpty { book.title = title }
        book.author = publication.metadata.authors.map(\.name).joined(separator: ", ")
        if case let .success(image?) = await publication.cover(),
           let data = image.preparingThumbnail(of: CGSize(width: 600, height: 900))?.jpegData(compressionQuality: 0.85)
            ?? image.jpegData(compressionQuality: 0.85) {
            try? data.write(to: coverURL(for: book))
        }
        publication.close()
        return book
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(books) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    #if DEBUG
    /// UI tests start with the sample books shipped in the test bundle's resources, if any.
    private func copyBundledSamples() {
        guard let folder = ProcessInfo.processInfo.environment["BOOKFLOW_SAMPLE_BOOKS"] else { return }
        let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? []
        for url in urls where ReadableBook.format(for: url) != nil {
            let destination = booksFolder.appendingPathComponent(url.lastPathComponent)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.copyItem(at: url, to: destination)
            }
        }
    }
    #endif
}

/// Opens local EPUB and PDF files as Readium publications.
@MainActor
final class ReadiumOpener {
    static let shared = ReadiumOpener()

    enum OpenError: LocalizedError {
        case notAFile
        case retrieve(String)
        case open(String)

        var errorDescription: String? {
            switch self {
            case .notAFile: return "The book file couldn't be found."
            case let .retrieve(message): return "The file couldn't be read. \(message)"
            case let .open(message): return "This book couldn't be opened. \(message)"
            }
        }
    }

    private let assetRetriever: AssetRetriever
    private let opener: PublicationOpener

    private init() {
        let httpClient = DefaultHTTPClient()
        assetRetriever = AssetRetriever(httpClient: httpClient)
        opener = PublicationOpener(parser: DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: assetRetriever,
            pdfFactory: DefaultPDFDocumentFactory()
        ))
    }

    func open(_ url: URL) async throws -> Publication {
        guard let fileURL = FileURL(url: url) else { throw OpenError.notAFile }
        let asset: Asset
        switch await assetRetriever.retrieve(url: fileURL) {
        case let .success(value): asset = value
        case let .failure(error): throw OpenError.retrieve(String(describing: error))
        }
        switch await opener.open(asset: asset, allowUserInteraction: false) {
        case let .success(publication): return publication
        case let .failure(error): throw OpenError.open(String(describing: error))
        }
    }
}
