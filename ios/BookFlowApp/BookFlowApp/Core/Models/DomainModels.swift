import Foundation

nonisolated struct User: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var displayName: String
}

nonisolated struct UserPreferenceProfile: Codable, Equatable, Sendable {
    var favoriteGenres: [Genre]
    var favoriteAuthors: [Author]
    var dislikedGenres: [Genre]
    var readingPace: ReadingPace

    static let empty = UserPreferenceProfile(
        favoriteGenres: [],
        favoriteAuthors: [],
        dislikedGenres: [],
        readingPace: .moderate
    )
}

nonisolated struct Author: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
}

nonisolated struct Genre: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
}

nonisolated struct Book: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let authors: [Author]
    let genres: [Genre]
    let description: String?
    let coverURL: URL?
    let pageCount: Int?
    let publicationYear: Int?
    let isbn10: String?
    let isbn13: String?
    /// Set for books on the home server; nil for Open Library and older saved books.
    var server: ServerBookInfo? = nil

    var authorLine: String { authors.map(\.name).joined(separator: ", ") }
}

/// What the home server knows about one of its books.
nonisolated struct ServerBookInfo: Codable, Hashable, Sendable {
    nonisolated enum MediaProfile: String, Codable, Sendable {
        /// Open with Readium's EPUB navigator (EPUBs, and FB2 converted on the server).
        case epub = "EPUB"
        case pdf = "PDF"
    }

    nonisolated struct File: Codable, Hashable, Sendable {
        /// `original`, or `epub` for the reader-ready copy.
        let rel: String
        /// Path on the server, like `/api/v1/books/{id}/file/epub`.
        let href: String
        let mediaType: String
    }

    let serverID: String
    let mediaProfile: MediaProfile
    /// The original file's type (EPUB, FB2, PDF).
    let mediaType: String
    let sizeBytes: Int64
    let files: [File]
    let language: String?
    let series: String?
    let seriesIndex: Double?
    let addedAt: Date?
    /// The server's raw subjects (EPUB subjects, FB2 genre codes); `Book.genres` holds their catalog genres.
    /// Optional so books saved before this field still decode.
    var tags: [String]? = nil

    /// The file the reader should download and open.
    var readerFile: File? {
        let preferred = mediaProfile == .epub ? "epub" : "original"
        return files.first { $0.rel == preferred } ?? files.first { $0.rel == "original" }
    }
}

nonisolated enum Shelf: String, Codable, CaseIterable, Identifiable, Sendable {
    case wantToRead = "want_to_read"
    case reading
    case finished
    case paused
    case dropped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wantToRead: return "Want to Read"
        case .reading: return "Reading"
        case .finished: return "Finished"
        case .paused: return "Paused"
        case .dropped: return "Dropped"
        }
    }
}

nonisolated enum ProgressUnit: String, Codable, Sendable {
    case page
    case percent
}

nonisolated enum ReadingPace: String, Codable, CaseIterable, Identifiable, Sendable {
    case slow
    case moderate
    case fast

    var id: String { rawValue }

    var title: String { rawValue.capitalized }
}

nonisolated struct ReadingProgress: Codable, Hashable, Sendable {
    var progressUnit: ProgressUnit
    var progressValue: Int

    func fraction(pageCount: Int?) -> Double? {
        let total: Int
        switch progressUnit {
        case .page:
            guard let pageCount, pageCount > 0 else { return nil }
            total = pageCount
        case .percent:
            total = 100
        }
        return min(max(Double(progressValue) / Double(total), 0), 1)
    }

    var label: String {
        progressUnit == .page ? "Page \(progressValue)" : "\(progressValue)% complete"
    }
}

nonisolated struct LibraryItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { book.id }
    let book: Book
    var shelf: Shelf
    var owned: Bool
    var personalRating: Int?
    var privateNote: String?
    var progress: ReadingProgress?
    /// When the book last moved to `.finished`; nil for books finished before this was recorded.
    var finishedAt: Date? = nil
}

nonisolated struct ReadingGoal: Codable, Equatable, Sendable {
    let year: Int
    var booksTarget: Int
    var booksCompleted: Int
}

nonisolated struct RecommendationItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { book.id }
    let book: Book
    let reason: String
    let score: Double
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
