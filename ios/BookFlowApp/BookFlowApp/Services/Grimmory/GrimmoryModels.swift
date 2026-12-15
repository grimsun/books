import Foundation

// Wire types for Grimmory's mobile API (`/api/v1/app/*`), checked against Grimmory v3.0.2.
// Grimmory is the home library server: it owns the book files, read status and reading positions.

nonisolated struct GrimmoryTokens: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
}

/// Grimmory's read statuses. Unknown values from newer servers decode as `.unset`.
nonisolated enum GrimmoryReadStatus: String, Codable, CaseIterable, Sendable {
    case unread = "UNREAD"
    case reading = "READING"
    case reReading = "RE_READING"
    case read = "READ"
    case partiallyRead = "PARTIALLY_READ"
    case paused = "PAUSED"
    case wontRead = "WONT_READ"
    case abandoned = "ABANDONED"
    case unset = "UNSET"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = GrimmoryReadStatus(rawValue: raw) ?? .unset
    }
}

nonisolated struct GrimmoryPage<Item: Decodable & Sendable>: Decodable, Sendable {
    let content: [Item]
    let page: Int
    let size: Int
    let totalElements: Int
    let totalPages: Int
    let hasNext: Bool
}

nonisolated struct GrimmoryBookSummary: Decodable, Identifiable, Hashable, Sendable {
    let id: Int64
    let title: String?
    let authors: [String]?
    let readStatus: GrimmoryReadStatus?
    let personalRating: Int?
    let seriesName: String?
    let seriesNumber: Double?
    let libraryId: Int64?
    let addedOn: Date?
    let lastReadTime: Date?
    /// 0–100.
    let readProgress: Double?
    /// EPUB, PDF, FB2, CBX, AUDIOBOOK, …
    let primaryFileType: String?
    let coverUpdatedOn: Date?
    let publishedDate: Date?
    let pageCount: Int?
    let fileSizeKb: Int64?
}

nonisolated struct GrimmoryShelfSummary: Decodable, Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let icon: String?
    let bookCount: Int?
}

nonisolated struct GrimmoryBookFile: Decodable, Identifiable, Hashable, Sendable {
    let id: Int64
    let bookId: Int64?
    let fileName: String?
    let bookType: String?
    let fileSizeKb: Int64?
    let extension_: String?

    enum CodingKeys: String, CodingKey {
        case id, bookId, fileName, bookType, fileSizeKb
        case extension_ = "extension"
    }
}

nonisolated struct GrimmoryEpubPosition: Decodable, Hashable, Sendable {
    let cfi: String?
    let href: String?
    let percentage: Double?
    let updatedAt: Date?
}

nonisolated struct GrimmoryPagePosition: Decodable, Hashable, Sendable {
    let page: Int?
    let percentage: Double?
    let updatedAt: Date?
}

nonisolated struct GrimmoryBookDetail: Decodable, Identifiable, Hashable, Sendable {
    let id: Int64
    let title: String?
    let subtitle: String?
    let authors: [String]?
    let description: String?
    let categories: [String]?
    let publisher: String?
    let publishedDate: Date?
    let pageCount: Int?
    let language: String?
    let readStatus: GrimmoryReadStatus?
    let personalRating: Int?
    let seriesName: String?
    let seriesNumber: Double?
    let libraryId: Int64?
    let libraryName: String?
    let shelves: [GrimmoryShelfSummary]?
    let lastReadTime: Date?
    let readProgress: Double?
    let primaryFileType: String?
    let fileTypes: [String]?
    let files: [GrimmoryBookFile]?
    let coverUpdatedOn: Date?
    /// EPUB, FB2, MOBI and AZW3 positions: a CFI from foliate-js, the same engine Grimmory's web reader uses.
    let epubProgress: GrimmoryEpubPosition?
    let pdfProgress: GrimmoryPagePosition?
}

/// A reading position, in the shape Grimmory's own readers write it, so every client resumes at the same place.
nonisolated struct GrimmoryFileProgress: Codable, Equatable, Sendable {
    let bookFileId: Int64
    /// EPUB-family: the CFI. PDF and comics: the 1-based page number as a string.
    let positionData: String?
    /// EPUB-family: the section href. Nil for page-based formats.
    let positionHref: String?
    /// 0–100, one decimal place like the web reader.
    let progressPercent: Double

    static func epub(fileID: Int64, cfi: String, href: String?, fraction: Double) -> GrimmoryFileProgress {
        GrimmoryFileProgress(bookFileId: fileID, positionData: cfi, positionHref: href,
                             progressPercent: percent(fraction))
    }

    static func page(fileID: Int64, page: Int, pageCount: Int) -> GrimmoryFileProgress {
        let fraction = pageCount > 0 ? Double(page) / Double(pageCount) : 0
        return GrimmoryFileProgress(bookFileId: fileID, positionData: String(page), positionHref: nil,
                                    progressPercent: percent(fraction))
    }

    private static func percent(_ fraction: Double) -> Double {
        (min(max(fraction, 0), 1) * 1000).rounded() / 10
    }
}

nonisolated struct GrimmoryBookQuery: Equatable, Sendable {
    enum Sort: String, Sendable { case title, addedOn, lastReadTime, publishedDate, seriesName }

    var page = 0
    var size = 50
    var sort: Sort = .title
    var ascending = true
    var libraryID: Int64?
    var shelfID: Int64?
    var search: String?

    var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "size", value: String(size)),
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "dir", value: ascending ? "asc" : "desc"),
        ]
        if let libraryID { items.append(URLQueryItem(name: "libraryId", value: String(libraryID))) }
        if let shelfID { items.append(URLQueryItem(name: "shelfId", value: String(shelfID))) }
        if let search, !search.isEmpty { items.append(URLQueryItem(name: "search", value: search)) }
        return items
    }
}

nonisolated enum GrimmoryCoverSize: Sendable {
    case thumbnail
    case full
}

nonisolated enum GrimmoryError: LocalizedError, Equatable, Sendable {
    case notSignedIn
    case invalidCredentials
    case forbidden
    case notFound
    case rateLimited
    case unreachable
    case invalidResponse
    case server(status: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sign in to your library to continue."
        case .invalidCredentials: return "That username and password didn't work."
        case .forbidden: return "Your library account isn't allowed to do that."
        case .notFound: return "This book is no longer in your library."
        case .rateLimited: return "Too many attempts. Wait a minute and try again."
        case .unreachable: return "Can't reach your library. Check that you're on the home network."
        case .invalidResponse: return "Your library sent an unexpected response."
        case let .server(status, message): return message ?? "Your library returned an error (\(status))."
        }
    }
}

nonisolated enum GrimmoryJSON {
    /// Grimmory (Spring/Jackson) writes Instants as ISO 8601 with up to nanosecond precision,
    /// LocalDateTimes without a zone, and LocalDates as plain dates.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            let text = try container.decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized date: \(text)")
            }
            return date
        }
        return decoder
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func parseDate(_ text: String) -> Date? {
        var value = text
        // Trim fractional seconds to milliseconds, which every ISO 8601 parser accepts.
        if let dot = value.firstIndex(of: ".") {
            let digitsEnd = value[value.index(after: dot)...].firstIndex { !$0.isNumber } ?? value.endIndex
            let digits = value[value.index(after: dot)..<digitsEnd]
            value.replaceSubrange(dot..<digitsEnd, with: digits.isEmpty ? "" : "." + digits.prefix(3))
        }
        if value.count == 10 { value += "T00:00:00Z" }
        if !(value.hasSuffix("Z") || value.dropFirst(19).contains("+") || value.dropFirst(19).contains("-")) {
            value += "Z"
        }
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? fractional.parse(value)) ?? (try? Date.ISO8601FormatStyle().parse(value))
    }
}
