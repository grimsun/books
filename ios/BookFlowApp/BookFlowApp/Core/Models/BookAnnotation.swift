import Foundation

/// A highlight, underline or note in a book, anchored by a Readium Locator.
/// `bookID` is the app's `Book.id`; for home-library books (`"server:<id>"`) it syncs with the server.
nonisolated struct BookAnnotation: Identifiable, Codable, Hashable, Sendable {
    nonisolated enum Style: String, Codable, CaseIterable, Sendable {
        case highlight
        case underline

        init(from decoder: Decoder) throws {
            // Another client may use a style this version doesn't know: show it as a highlight.
            self = Style(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .highlight
        }
    }

    nonisolated enum Color: String, Codable, CaseIterable, Sendable {
        case yellow, green, blue, pink, purple

        init(from decoder: Decoder) throws {
            self = Color(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .yellow
        }
    }

    /// A UUID string, chosen on the device so annotations can be made offline.
    let id: String
    let bookID: String
    /// Readium `Locator` JSON (`try locator.jsonString()`); nil once deleted.
    var locatorJSON: String?
    var style: Style
    var color: Color
    var note: String?
    let created: Date
    var modified: Date
    var deleted: Bool
    /// The device that last changed it, when known.
    var deviceName: String?

    init(id: String = UUID().uuidString, bookID: String, locatorJSON: String, style: Style = .highlight,
         color: Color = .yellow, note: String? = nil, created: Date = Date(), modified: Date? = nil,
         deleted: Bool = false, deviceName: String? = nil) {
        self.id = id
        self.bookID = bookID
        self.locatorJSON = locatorJSON
        self.style = style
        self.color = color
        self.note = note
        self.created = created
        self.modified = modified ?? created
        self.deleted = deleted
        self.deviceName = deviceName
    }

    /// The home-library id for `"server:<id>"` books; nil for books only on this device.
    var serverBookID: String? {
        bookID.hasPrefix("server:") ? String(bookID.dropFirst("server:".count)) : nil
    }

    /// The highlighted text Readium stored in the locator (`text.highlight`).
    var highlightText: String? { locatorObject?["text"].flatMap { ($0 as? [String: Any])?["highlight"] as? String } }

    /// 0...1 through the book, for ordering (`locations.totalProgression`).
    var totalProgression: Double? {
        let locations = locatorObject?["locations"] as? [String: Any]
        return (locations?["totalProgression"] as? NSNumber)?.doubleValue
    }

    /// The chapter title Readium stored in the locator.
    var chapterTitle: String? { locatorObject?["title"] as? String }

    private var locatorObject: [String: Any]? {
        locatorJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }
}

extension Array where Element == BookAnnotation {
    /// Live annotations in reading order.
    nonisolated var inReadingOrder: [BookAnnotation] {
        filter { !$0.deleted }.sorted {
            let lhs = $0.totalProgression ?? 0, rhs = $1.totalProgression ?? 0
            return lhs != rhs ? lhs < rhs : $0.created < $1.created
        }
    }
}
