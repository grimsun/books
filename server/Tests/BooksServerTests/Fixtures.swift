import Foundation
import ZIPFoundation
@testable import BooksServer

/// Small books built in code, so tests need no binary fixtures.
enum Fixtures {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("books-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func epub(title: String = "Dune", author: String = "Frank Herbert", withCover: Bool = true,
                     seriesIndex: String = "1") throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        func add(_ path: String, _ data: Data) throws {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        try add("mimetype", Data("application/epub+zip".utf8))
        try add("META-INF/container.xml", Data("""
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.utf8))
        let cover = withCover ? "<item id=\"cov\" href=\"images/cover%20art.png\" media-type=\"image/png\" properties=\"cover-image\"/>" : ""
        try add("OPS/package.opf", Data("""
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
          <dc:identifier id="id">urn:isbn:978-0-441-17271-9</dc:identifier>
          <dc:title>\(title)</dc:title>
          <dc:creator opf:role="aut">\(author)</dc:creator>
          <dc:creator opf:role="ill">Someone Else</dc:creator>
          <dc:language>en</dc:language>
          <dc:description>&lt;p&gt;A desert &amp;amp; spice.&lt;/p&gt;</dc:description>
          <dc:date>1965-08-01</dc:date>
          <meta name="calibre:series" content="Dune Chronicles"/>
          <meta name="calibre:series_index" content="\(seriesIndex)"/>
        </metadata>
        <manifest><item id="t" href="text.xhtml" media-type="application/xhtml+xml"/>\(cover)</manifest>
        <spine><itemref idref="t"/></spine>
        </package>
        """.utf8))
        try add("OPS/text.xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Hi</p></body></html>".utf8))
        if withCover { try add("OPS/images/cover art.png", png) }
        return archive.data!
    }

    static func fb2(encoding: String.Encoding = .utf8, encodingName: String = "UTF-8") -> Data {
        let text = """
        <?xml version="1.0" encoding="\(encodingName)"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        <description>
          <title-info>
            <genre>nonf_publicism</genre>
            <author><first-name>Малкольм</first-name><last-name>Гладуэлл</last-name></author>
            <book-title>Гении и аутсайдеры</book-title>
            <annotation><p>Почему одним всё, а другим ничего?</p></annotation>
            <coverpage><image l:href="#cover.png"/></coverpage>
            <lang>ru</lang>
            <sequence name="Сбербанк" number="3"/>
          </title-info>
          <publish-info><publisher>Манн</publisher><year>2009</year><isbn>978-5-91657-001-1</isbn></publish-info>
        </description>
        <body>
          <title><p>Гении и аутсайдеры</p></title>
          <section id="ch1">
            <title><p>Глава 1</p><p>Эффект Матфея</p></title>
            <epigraph><p>Ибо всякому имеющему дастся</p><text-author>Матфей</text-author></epigraph>
            <p>Текст с <emphasis>курсивом</emphasis> и сноской<a l:href="#n1" type="note">[1]</a> &amp; ссылкой на <a l:href="#ch2">главу 2</a>.</p>
            <empty-line/>
            <image l:href="#cover.png"/>
          </section>
          <section id="ch2">
            <title><p>Глава 2</p></title>
            <section><title><p>Часть</p></title><p>Вложенный &lt;текст&gt;</p></section>
          </section>
        </body>
        <body name="notes">
          <section id="n1"><title><p>1</p></title><p>Примечание.</p></section>
        </body>
        <binary id="cover.png" content-type="image/png">\(png.base64EncodedString())</binary>
        </FictionBook>
        """
        return text.data(using: encoding)!
    }

    /// A minimal PDF whose Info dictionary has a UTF-16 hex title and a literal author.
    static func pdf() -> Data {
        let title = "FEFF" + "Почему".utf16.map { String(format: "%04X", $0) }.joined()
        return Data("""
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj
        3 0 obj << /Title <\(title)> /TitleSort (zzz) /Author (Daron Acemoglu \\(ed.\\)) /Producer (test) >> endobj
        trailer << /Root 1 0 R /Info 3 0 R >>
        %%EOF
        """.utf8)
    }
}
