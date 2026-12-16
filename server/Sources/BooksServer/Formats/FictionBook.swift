import Foundation
import ZIPFoundation

/// FictionBook 2 (.fb2 and .fb2.zip): metadata, cover, and conversion to EPUB 3 for Readium.
struct FictionBook {
    let root: XMLTreeNode

    init(url: URL) throws {
        root = try XMLTree.parse(Self.load(url))
        guard root.name == "FictionBook" else { throw FormatError.invalid("FictionBook root") }
    }

    init(data: Data) throws {
        root = try XMLTree.parse(data)
        guard root.name == "FictionBook" else { throw FormatError.invalid("FictionBook root") }
    }

    static func load(_ url: URL) throws -> Data {
        guard BookFormat(fileName: url.lastPathComponent) == .fb2zip else { return try Data(contentsOf: url) }
        let archive = try Archive(url: url, accessMode: .read)
        guard let entry = archive.first(where: { $0.path.lowercased().hasSuffix(".fb2") }) else {
            throw FormatError.missing(".fb2 inside the zip")
        }
        var data = Data()
        _ = try archive.extract(entry, skipCRC32: true) { data.append($0) }
        return data
    }

    private var titleInfo: XMLTreeNode? { root.find(["description", "title-info"]) }

    var metadata: BookMetadata {
        let info = titleInfo
        var metadata = BookMetadata(title: info?.child("book-title")?.text ?? "")
        metadata.authors = (info?.children("author") ?? []).compactMap(Self.authorName)
        metadata.language = info?.child("lang")?.text
        metadata.summary = info?.child("annotation")?.text
        metadata.subjects = (info?.children("genre") ?? []).map(\.text).filter { !$0.isEmpty }
        if let sequence = info?.child("sequence"), let name = sequence.attribute("name"), !name.isEmpty {
            metadata.series = name
            metadata.seriesIndex = sequence.attribute("number").flatMap(Double.init)
        }
        let publishInfo = root.find(["description", "publish-info"])
        metadata.publisher = publishInfo?.child("publisher")?.text
        metadata.isbn = publishInfo?.child("isbn")?.text.filter { $0.isNumber || $0 == "X" }.nilIfEmpty
        metadata.published = publishInfo?.child("year")?.text.nilIfEmpty
            ?? info?.child("date")?.attribute("value") ?? info?.child("date")?.text.nilIfEmpty
        return metadata
    }

    var cover: CoverImage? {
        guard let href = titleInfo?.child("coverpage")?.child("image")?.attribute("href") else { return nil }
        return binary(id: String(href.drop { $0 == "#" }))
    }

    func binary(id: String) -> CoverImage? {
        guard let element = root.children("binary").first(where: { $0.attribute("id") == id }),
              let data = Data(base64Encoded: element.text.filter { !$0.isWhitespace }) else { return nil }
        return CoverImage(data: data, mediaType: element.attribute("content-type") ?? EPUBReader.mediaType(forImage: id))
    }

    private static func authorName(_ author: XMLTreeNode) -> String? {
        let parts = ["first-name", "middle-name", "last-name"].compactMap { author.child($0)?.text.nilIfEmpty }
        return parts.isEmpty ? author.child("nickname")?.text.nilIfEmpty : parts.joined(separator: " ")
    }

    // MARK: EPUB conversion

    /// Builds an EPUB 3: one XHTML file per top-level section of the main body, a notes file for
    /// note bodies, images from `<binary>`, and a navigation document.
    func epub(identifier: String, modified: Date = Date()) throws -> Data {
        let bodies = root.children("body")
        guard let main = bodies.first(where: { $0.attribute("name") == nil }) ?? bodies.first else {
            throw FormatError.missing("FictionBook body")
        }
        let noteBodies = bodies.filter { $0 !== main }

        // Plan the chapter files first, so links to any id can point at the right file.
        var chapters: [(file: String, title: String, nodes: [XMLTreeNode])] = []
        let intro = main.children.filter { $0.name != "section" }
        let sections = main.children("section")
        if sections.isEmpty {
            chapters.append(("text0.xhtml", metadata.title, main.children))
        } else {
            if !intro.isEmpty { chapters.append(("text0.xhtml", metadata.title, intro)) }
            for section in sections {
                let title = section.child("title")?.text.nilIfEmpty ?? metadata.title
                chapters.append(("text\(chapters.count).xhtml", title, [section]))
            }
        }
        var fileForID: [String: String] = [:]
        for chapter in chapters {
            for node in chapter.nodes { Self.collectIDs(node, file: chapter.file, into: &fileForID) }
        }
        for body in noteBodies { Self.collectIDs(body, file: "notes.xhtml", into: &fileForID) }

        let language = metadata.language?.nilIfEmpty ?? "und"
        var renderer = Renderer(fileForID: fileForID)
        var files: [(path: String, data: Data)] = []
        for chapter in chapters {
            let body = chapter.nodes.map { renderer.render($0, level: 1) }.joined()
            files.append(("OEBPS/" + chapter.file, Data(Self.xhtml(title: chapter.title, language: language, body: body).utf8)))
        }
        if !noteBodies.isEmpty {
            let body = noteBodies.map { renderer.render($0, level: 1) }.joined()
            files.append(("OEBPS/notes.xhtml", Data(Self.xhtml(title: "Notes", language: language, body: body).utf8)))
        }

        let coverID = titleInfo?.child("coverpage")?.child("image")?.attribute("href").map { String($0.drop { $0 == "#" }) }
        var images: [(id: String, file: String, mediaType: String)] = []
        for (index, element) in root.children("binary").enumerated() {
            guard let id = element.attribute("id"), let image = binary(id: id) else { continue }
            let file = "images/" + Renderer.imageFileName(id)
            images.append(("img\(index)", file, image.mediaType))
            files.append(("OEBPS/" + file, image.data))
        }

        let nav = chapters.map { "<li><a href=\"\($0.file)\">\(Renderer.escape($0.title))</a></li>" }.joined()
        files.append(("OEBPS/nav.xhtml", Data(Self.xhtml(
            title: metadata.title, language: language,
            body: "<nav epub:type=\"toc\" id=\"toc\"><h1>\(Renderer.escape(metadata.title))</h1><ol>\(nav)</ol></nav>").utf8)))
        files.append(("OEBPS/style.css", Data(Self.stylesheet.utf8)))

        let coverFile = coverID.map { "images/" + Renderer.imageFileName($0) }
        var manifest = [
            "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
            "<item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>",
        ]
        manifest += chapters.enumerated().map { "<item id=\"c\($0.offset)\" href=\"\($0.element.file)\" media-type=\"application/xhtml+xml\"/>" }
        if !noteBodies.isEmpty { manifest.append("<item id=\"notes\" href=\"notes.xhtml\" media-type=\"application/xhtml+xml\"/>") }
        manifest += images.map {
            let properties = $0.file == coverFile ? " properties=\"cover-image\"" : ""
            return "<item id=\"\($0.id)\" href=\"\(Renderer.escape($0.file))\" media-type=\"\($0.mediaType)\"\(properties)/>"
        }
        var spine = chapters.indices.map { "<itemref idref=\"c\($0)\"/>" }
        if !noteBodies.isEmpty { spine.append("<itemref idref=\"notes\" linear=\"no\"/>") }
        let coverMeta = images.first { $0.file == coverFile }.map { "<meta name=\"cover\" content=\"\($0.id)\"/>" } ?? ""
        let creators = metadata.authors.map { "<dc:creator>\(Renderer.escape($0))</dc:creator>" }.joined()
        let stamp = ISO8601DateFormatter().string(from: modified)
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="\(language)">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">urn:books:\(Renderer.escape(identifier))</dc:identifier>
        <dc:title>\(Renderer.escape(metadata.title))</dc:title>\(creators)
        <dc:language>\(language)</dc:language>
        <meta property="dcterms:modified">\(stamp)</meta>\(coverMeta)
        </metadata>
        <manifest>\(manifest.joined(separator: "\n"))</manifest>
        <spine>\(spine.joined())</spine>
        </package>
        """
        files.append(("OEBPS/content.opf", Data(opf.utf8)))

        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """

        let archive = try Archive(data: Data(), accessMode: .create)
        try Self.add("mimetype", Data("application/epub+zip".utf8), to: archive, compress: false)
        try Self.add("META-INF/container.xml", Data(container.utf8), to: archive, compress: true)
        for file in files {
            try Self.add(file.path, file.data, to: archive, compress: !file.path.hasPrefix("OEBPS/images/"))
        }
        guard let data = archive.data else { throw FormatError.invalid("EPUB archive") }
        return data
    }

    private static func add(_ path: String, _ data: Data, to archive: Archive, compress: Bool) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                             compressionMethod: compress ? .deflate : .none) { position, size in
            data.subdata(in: Int(position)..<Int(position) + size)
        }
    }

    private static func collectIDs(_ node: XMLTreeNode, file: String, into map: inout [String: String]) {
        if let id = node.attribute("id") { map[id] = file }
        for child in node.children { collectIDs(child, file: file, into: &map) }
    }

    private static func xhtml(title: String, language: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(language)" lang="\(language)">
        <head><meta charset="UTF-8"/><title>\(Renderer.escape(title))</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
        <body>\(body)</body>
        </html>
        """
    }

    private static let stylesheet = """
    p { margin: 0; text-indent: 1.5em; }
    h1, h2, h3, h4, h5, h6 { text-align: center; text-indent: 0; margin: 1.2em 0 0.8em; }
    .subtitle { text-align: center; text-indent: 0; margin: 1em 0; }
    .empty-line { margin: 0.5em 0; }
    blockquote { margin: 1em 2em; }
    .epigraph { font-style: italic; margin-left: 30%; }
    .text-author { text-align: right; font-style: normal; }
    .poem { margin: 1em 2em; }
    .stanza { margin-bottom: 1em; }
    .v { text-indent: 0; }
    .image { text-align: center; text-indent: 0; margin: 1em 0; }
    img { max-width: 100%; }
    table { border-collapse: collapse; margin: 1em auto; }
    td, th { border: 1px solid; padding: 0.2em 0.4em; }
    """

    /// FictionBook elements to XHTML.
    struct Renderer {
        let fileForID: [String: String]

        mutating func render(_ node: XMLTreeNode, level: Int) -> String {
            let id = node.attribute("id").map { " id=\"\(Self.escape($0))\"" } ?? ""
            switch node.name {
            case "body": return children(of: node, level: level)
            case "section": return "<section\(id)>" + children(of: node, level: min(level + 1, 6)) + "</section>"
            case "title":
                let heading = "h\(max(1, min(level - 1, 6)))"
                let lines = node.children.filter { $0.name == "p" }.map { inline($0) }
                return "<\(heading)\(id)>" + (lines.isEmpty ? inline(node) : lines.joined(separator: "<br/>")) + "</\(heading)>"
            case "subtitle": return "<p class=\"subtitle\"\(id)><strong>" + inline(node) + "</strong></p>"
            case "p": return "<p\(id)>" + inline(node) + "</p>"
            case "empty-line": return "<p class=\"empty-line\">&#160;</p>"
            case "epigraph": return "<blockquote class=\"epigraph\"\(id)>" + children(of: node, level: level) + "</blockquote>"
            case "cite": return "<blockquote class=\"cite\"\(id)>" + children(of: node, level: level) + "</blockquote>"
            case "text-author": return "<p class=\"text-author\">" + inline(node) + "</p>"
            case "poem": return "<div class=\"poem\"\(id)>" + children(of: node, level: level) + "</div>"
            case "stanza": return "<div class=\"stanza\">" + children(of: node, level: level) + "</div>"
            case "v": return "<p class=\"v\">" + inline(node) + "</p>"
            case "image": return "<div class=\"image\"\(id)>" + image(node) + "</div>"
            case "table": return "<table\(id)>" + children(of: node, level: level) + "</table>"
            case "tr": return "<tr>" + children(of: node, level: level) + "</tr>"
            case "td", "th": return "<\(node.name)>" + inline(node) + "</\(node.name)>"
            case "annotation": return "<div class=\"annotation\"\(id)>" + children(of: node, level: level) + "</div>"
            default: return children(of: node, level: level)
            }
        }

        private mutating func children(of node: XMLTreeNode, level: Int) -> String {
            node.children.map { render($0, level: level) }.joined()
        }

        private func inline(_ node: XMLTreeNode) -> String {
            node.content.map { item -> String in
                switch item {
                case let .text(text): return Self.escape(text)
                case let .element(child):
                    switch child.name {
                    case "emphasis": return "<em>" + inline(child) + "</em>"
                    case "strong": return "<strong>" + inline(child) + "</strong>"
                    case "strikethrough": return "<del>" + inline(child) + "</del>"
                    case "sub", "sup", "code": return "<\(child.name)>" + inline(child) + "</\(child.name)>"
                    case "image": return image(child)
                    case "a": return link(child)
                    default: return inline(child)
                    }
                }
            }.joined()
        }

        private func link(_ node: XMLTreeNode) -> String {
            let href = node.attribute("href") ?? ""
            var target = href
            if href.hasPrefix("#") {
                let id = String(href.dropFirst())
                target = (fileForID[id] ?? "") + href
            }
            let noteType = node.attribute("type") == "note" ? " epub:type=\"noteref\"" : ""
            return "<a href=\"\(Self.escape(target))\"\(noteType)>" + inline(node) + "</a>"
        }

        private func image(_ node: XMLTreeNode) -> String {
            guard let href = node.attribute("href"), href.hasPrefix("#") else { return "" }
            return "<img src=\"images/\(Self.escape(Self.imageFileName(String(href.dropFirst()))))\" alt=\"\"/>"
        }

        static func imageFileName(_ id: String) -> String {
            let safe = id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0) ? String($0) : "_" }.joined()
            return safe.isEmpty ? "image" : safe
        }

        static func escape(_ text: String) -> String {
            var result = ""
            result.reserveCapacity(text.count)
            for character in text {
                switch character {
                case "&": result += "&amp;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                case "\"": result += "&quot;"
                default: result.append(character)
                }
            }
            return result
        }
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
