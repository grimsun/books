import Foundation
import ZIPFoundation

struct CoverImage: Sendable {
    let data: Data
    let mediaType: String
}

enum FormatError: Error, CustomStringConvertible {
    case missing(String)
    case invalid(String)

    var description: String {
        switch self {
        case let .missing(what): return "Missing \(what)"
        case let .invalid(what): return "Invalid \(what)"
        }
    }
}

enum EPUBReader {
    struct Package {
        let metadata: BookMetadata
        let coverPath: String?
    }

    static func metadata(of url: URL) throws -> BookMetadata {
        try package(in: Archive(url: url, accessMode: .read)).metadata
    }

    static func cover(of url: URL) throws -> CoverImage? {
        let archive = try Archive(url: url, accessMode: .read)
        guard let path = try package(in: archive).coverPath else { return nil }
        return CoverImage(data: try read(path, from: archive), mediaType: mediaType(forImage: path))
    }

    static func package(in archive: Archive) throws -> Package {
        let container = try XMLTree.parse(read("META-INF/container.xml", from: archive))
        guard let opfPath = container.descendants("rootfile").first?.attribute("full-path") else {
            throw FormatError.missing("rootfile in container.xml")
        }
        let opf = try XMLTree.parse(read(opfPath, from: archive))
        let base = (opfPath as NSString).deletingLastPathComponent
        guard let metadataElement = opf.child("metadata") else { throw FormatError.missing("OPF metadata") }

        let elements = metadataElement.children
        func values(_ name: String) -> [String] {
            elements.filter { $0.name == name }.map(\.text).filter { !$0.isEmpty }
        }
        func meta(_ name: String) -> String? {
            elements.first { $0.name == "meta" && $0.attribute("name") == name }?.attribute("content")
        }

        let creators = elements.filter { $0.name == "creator" }
        let authors = creators.filter { ($0.attribute("role") ?? "aut") == "aut" }.map(\.text)
        var metadata = BookMetadata(title: values("title").first ?? "")
        metadata.authors = (authors.isEmpty ? creators.map(\.text) : authors).filter { !$0.isEmpty }
        metadata.language = values("language").first
        metadata.summary = values("description").first.map(stripHTML)
        metadata.publisher = values("publisher").first
        metadata.published = values("date").first
        metadata.subjects = values("subject")
        metadata.isbn = elements.filter { $0.name == "identifier" }.compactMap { isbn(in: $0) }.first
        if let series = meta("calibre:series") {
            metadata.series = series
            metadata.seriesIndex = meta("calibre:series_index").flatMap(Double.init)
        } else if let collection = elements.first(where: {
            $0.name == "meta" && $0.attribute("property") == "belongs-to-collection"
        }) {
            metadata.series = collection.text
            let id = collection.attribute("id").map { "#" + $0 }
            metadata.seriesIndex = elements.first {
                $0.name == "meta" && $0.attribute("property") == "group-position" && $0.attribute("refines") == id
            }.flatMap { Double($0.text) }
        }

        let items = opf.child("manifest")?.children("item") ?? []
        var coverItem = items.first { ($0.attribute("properties") ?? "").split(separator: " ").contains("cover-image") }
        if coverItem == nil, let coverID = meta("cover") {
            coverItem = items.first { $0.attribute("id") == coverID }
        }
        if coverItem == nil {
            coverItem = items.first {
                ($0.attribute("media-type") ?? "").hasPrefix("image/") && ($0.attribute("id") ?? "").lowercased().contains("cover")
            }
        }
        let coverPath = coverItem?.attribute("href").map { resolve($0, against: base) }
        return Package(metadata: metadata, coverPath: coverPath)
    }

    static func read(_ path: String, from archive: Archive) throws -> Data {
        guard let entry = archive[path] ?? archive.first(where: { $0.path.lowercased() == path.lowercased() }) else {
            throw FormatError.missing(path)
        }
        var data = Data()
        _ = try archive.extract(entry, skipCRC32: true) { data.append($0) }
        return data
    }

    static func resolve(_ href: String, against base: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        let joined = base.isEmpty ? decoded : base + "/" + decoded
        var parts: [Substring] = []
        for part in joined.split(separator: "/") {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    static func mediaType(forImage path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        default: return "image/jpeg"
        }
    }

    private static func isbn(in identifier: XMLTreeNode) -> String? {
        let value = identifier.text
        let scheme = (identifier.attribute("scheme") ?? "").lowercased()
        let digits = value.filter { $0.isNumber || $0 == "X" || $0 == "x" }
        if scheme == "isbn" || value.lowercased().hasPrefix("urn:isbn:") || value.lowercased().hasPrefix("isbn") {
            return digits.isEmpty ? nil : digits
        }
        let plain = value.replacingOccurrences(of: "-", with: "")
        return (plain.count == 13 && plain.hasPrefix("97") && plain.allSatisfy(\.isNumber)) ? plain : nil
    }

    static func stripHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
