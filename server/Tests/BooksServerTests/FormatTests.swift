import Foundation
import Testing
import ZIPFoundation
@testable import BooksServer

@Suite struct FormatTests {
    @Test func koreaderHashMatchesKOReadersAlgorithm() throws {
        // Reference digests from an independent implementation of frontend/util.lua partialMD5.
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (size, expected) in [(3_000_000, "da96d9df9e3ed2a4e922f3641ba40600"), (1500, "a5fcf6debbdcc01aaa4dc9dfb5c8ae5a"),
                                 (1024, "9ee0a0e0c0bc0f1ff29d663d1fdf0743"), (10, "c56bd5480f6e5413cb62a0ad9666613a")] {
            let url = directory.appendingPathComponent("\(size).bin")
            try Data((0..<size).map { UInt8($0 % 251) }).write(to: url)
            #expect(try KOReaderHash.partialMD5(of: url) == expected, "size \(size)")
        }
        #expect(KOReaderHash.userKey(forPassword: "secret-password") == "2304d4770a72d09106045fea654c4188")
    }

    @Test(arguments: [
        ("Kurzweil, Ray - The Singularity Is Near [v1.3 PROPER].pdf", "The Singularity Is Near", ["Ray Kurzweil"], nil as String?),
        ("Practical Electronics for Inventors, 4th Edition ( PDFDrive ).pdf", "Practical Electronics for Inventors, 4th Edition", [], nil),
        ("William_James_The_Varieties_Of_Religious_Experience_1902.pdf", "The Varieties Of Religious Experience", ["William James"], "1902"),
        ("Гладуэлл М. - Гении и аутсайдеры - Почему одним все, а другим ничего - 2009.fb2", "Гении и аутсайдеры", ["Гладуэлл М."], "2009"),
        ("Д.Аджемоглу, Дж.А.Робинсон - Почему одни страны богатые, а другие бедные (Библиотека Сбербанка) - 2015.pdf",
         "Почему одни страны богатые, а другие бедные", ["Д. Аджемоглу", "Дж. А. Робинсон"], "2015"),
    ])
    func fileNamesOfTheRealLibrary(fileName: String, title: String, authors: [String], year: String?) {
        let metadata = FileNameMetadata.parse(fileName)
        #expect(metadata.title == title)
        #expect(metadata.authors == authors)
        #expect(metadata.published == year)
    }

    @Test func epubMetadataAndCover() throws {
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("dune.epub")
        try Fixtures.epub().write(to: url)

        let metadata = try EPUBReader.metadata(of: url)
        #expect(metadata.title == "Dune")
        #expect(metadata.authors == ["Frank Herbert"])
        #expect(metadata.language == "en")
        #expect(metadata.summary == "A desert & spice.")
        #expect(metadata.isbn == "9780441172719")
        #expect(metadata.series == "Dune Chronicles")
        #expect(metadata.seriesIndex == 1)
        let cover = try #require(try EPUBReader.cover(of: url))
        #expect(cover.data == Fixtures.png)
        #expect(cover.mediaType == "image/png")
    }

    @Test func fictionBookMetadataAndCoverFromWindows1251() throws {
        let book = try FictionBook(data: Fixtures.fb2(encoding: .windowsCP1251, encodingName: "windows-1251"))
        let metadata = book.metadata
        #expect(metadata.title == "Гении и аутсайдеры")
        #expect(metadata.authors == ["Малкольм Гладуэлл"])
        #expect(metadata.language == "ru")
        #expect(metadata.summary == "Почему одним всё, а другим ничего?")
        #expect(metadata.series == "Сбербанк")
        #expect(metadata.seriesIndex == 3)
        #expect(metadata.publisher == "Манн")
        #expect(metadata.published == "2009")
        #expect(metadata.isbn == "9785916570011")
        #expect(book.cover?.data == Fixtures.png)
    }

    @Test func fictionBookConvertsToAReadableEPUB() throws {
        let data = try FictionBook(data: Fixtures.fb2()).epub(identifier: "abc", modified: Date(timeIntervalSince1970: 0))
        let archive = try Archive(data: data, accessMode: .read)
        #expect(archive.makeIterator().next()?.path == "mimetype")

        let package = try EPUBReader.package(in: archive)
        #expect(package.metadata.title == "Гении и аутсайдеры")
        #expect(package.metadata.authors == ["Малкольм Гладуэлл"])
        #expect(package.coverPath == "OEBPS/images/cover.png")
        #expect(try EPUBReader.read("OEBPS/images/cover.png", from: archive) == Fixtures.png)

        let intro = String(decoding: try EPUBReader.read("OEBPS/text0.xhtml", from: archive), as: UTF8.self)
        #expect(intro.contains("<h1>Гении и аутсайдеры</h1>"))
        let chapter = String(decoding: try EPUBReader.read("OEBPS/text1.xhtml", from: archive), as: UTF8.self)
        #expect(chapter.contains("<section id=\"ch1\"><h1>Глава 1<br/>Эффект Матфея</h1>"))
        #expect(chapter.contains("<em>курсивом</em>"))
        #expect(chapter.contains("<a href=\"notes.xhtml#n1\" epub:type=\"noteref\">[1]</a> &amp; ссылкой"))
        #expect(chapter.contains("<a href=\"text2.xhtml#ch2\">главу 2</a>"))
        #expect(chapter.contains("<blockquote class=\"epigraph\">"))
        #expect(chapter.contains("<img src=\"images/cover.png\" alt=\"\"/>"))
        let nested = String(decoding: try EPUBReader.read("OEBPS/text2.xhtml", from: archive), as: UTF8.self)
        #expect(nested.contains("<h2>Часть</h2><p>Вложенный &lt;текст&gt;</p>"))
        let notes = String(decoding: try EPUBReader.read("OEBPS/notes.xhtml", from: archive), as: UTF8.self)
        #expect(notes.contains("<section id=\"n1\">"))
        let nav = String(decoding: try EPUBReader.read("OEBPS/nav.xhtml", from: archive), as: UTF8.self)
        #expect(nav.contains("<a href=\"text1.xhtml\">Глава 1 Эффект Матфея</a>"))
        let opf = String(decoding: try EPUBReader.read("OEBPS/content.opf", from: archive), as: UTF8.self)
        #expect(opf.contains("<itemref idref=\"notes\" linear=\"no\"/>"))
        #expect(opf.contains("dcterms:modified"))
    }

    @Test func pdfInfoDictionaryWithoutPoppler() throws {
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("book.pdf")
        try Fixtures.pdf().write(to: url)
        let metadata = try #require(PDFReader.infoDictionary(url))
        #expect(metadata.title == "Почему")
        #expect(metadata.authors == ["Daron Acemoglu (ed.)"])
    }

    @Test func pdfMetadataDefersToADeliberateFileName() throws {
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pdf = { (title: String, author: String) in
            Data("%PDF-1.4\n1 0 obj << /Title (\(title)) /Author (\(author)) >> endobj\ntrailer << /Info 1 0 R >>\n".utf8)
        }
        let kurzweil = directory.appendingPathComponent("Kurzweil, Ray - The Singularity Is Near [v1.3 PROPER].pdf")
        try pdf("The Singularity Is Near", "Kaizoku").write(to: kurzweil)
        var metadata = LibraryScanner.metadata(for: kurzweil, format: .pdf)
        #expect(metadata.authors == ["Ray Kurzweil"])
        #expect(metadata.title == "The Singularity Is Near")

        let james = directory.appendingPathComponent("William_James_The_Varieties_Of_Religious_Experience_1902.pdf")
        try pdf("William_James_The_Varieties_Of_Religious_Experience_1902", "").write(to: james)
        metadata = LibraryScanner.metadata(for: james, format: .pdf)
        #expect(metadata.title == "The Varieties Of Religious Experience")
        #expect(metadata.authors == ["William James"])
        #expect(metadata.published == "1902")
    }

    @Test func junkTitlesFallBackToTheFileName() {
        #expect(!LibraryScanner.isUsefulTitle("Microsoft Word - draft.doc"))
        #expect(!LibraryScanner.isUsefulTitle("untitled"))
        #expect(LibraryScanner.isUsefulTitle("The Singularity Is Near"))
    }
}
