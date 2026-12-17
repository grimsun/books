import Foundation
import Testing
@testable import BookflowCore

struct GenreCatalogTests {
    private func names(_ subjects: [String], limit: Int = 3) -> [String] {
        GenreCatalog.genres(for: subjects, limit: limit).map(\.name)
    }

    @Test func openLibrarySubjectsMapToCatalogGenresAndNoiseIsDropped() {
        #expect(names(["Birthdays", "Dreams", "Anarchism", "Recommended", "Fiction"]).isEmpty)
        #expect(names(["Fiction", "Science fiction", "Space opera", "Fantasy fiction"]) == ["Science Fiction", "Fantasy"])
        #expect(names(["Detective and mystery stories", "Murder", "Thrillers"]) == ["Mystery", "Thriller"])
        #expect(names(["English literature", "History and criticism"]).isEmpty)
        #expect(names(["Magic realism (Literature)", "Classic Literature"]) == ["Literary Fiction", "Classics"])
        #expect(names(["Popular science", "Science fiction"]) == ["Science", "Science Fiction"])
        #expect(names(["Love", "Childhood"]) == [])
    }

    @Test func epubSubjectsAndFictionBookCodesMap() {
        #expect(names(["Fiction / Science Fiction / General"]) == ["Science Fiction"])
        #expect(names(["sf_fantasy"]) == ["Fantasy"])
        #expect(names(["sf_space", "sf_social"]) == ["Science Fiction"])
        #expect(names(["prose_rus_classic"]) == ["Classics"])
        #expect(names(["det_classic"]) == ["Classics", "Mystery"])
        #expect(names(["sci_history"]) == ["History"])
        #expect(names(["love_contemporary", "child_tale"]) == ["Romance", "Children's"])
    }

    @Test func keepsTheAppsExistingGenreIDsAndLimits() {
        #expect(GenreCatalog.genre(id: "genre_fantasy")?.name == "Fantasy")
        #expect(GenreCatalog.genre(id: "genre_scifi")?.name == "Science Fiction")
        #expect(GenreCatalog.genre(id: "genre_literary")?.name == "Literary Fiction")
        #expect(GenreCatalog.genre(id: "genre_classics")?.name == "Classics")
        #expect(Set(GenreCatalog.all.map(\.id)).count == GenreCatalog.all.count)
        #expect(names(["fantasy", "horror", "romance", "poetry"], limit: 2).count == 2)
        #expect(GenreCatalog.discoverySubject(for: GenreCatalog.genre(id: "genre_classics")!) == "classic literature")
        #expect(GenreCatalog.discoverySubject(for: GenreCatalog.genre(id: "genre_fantasy")!) == "fantasy")
        #expect(GenreCatalog.discoverySubject(for: Genre(id: "other", name: "Cozy Mystery")) == "cozy mystery")
    }

    @Test func serverBooksGetCatalogGenresAndKeepRawTags() throws {
        let json = #"""
        {"id":"b1","libraryId":"l1","name":"x","url":"/x","size":"1 MiB","sizeBytes":1,"created":"2026-12-01T10:00:00Z",
         "fileLastModified":"2026-12-01T10:00:00Z",
         "metadata":{"title":"Пикник на обочине","authors":[{"name":"Стругацкие","role":"writer"}],"tags":["sf_social","sf"]},
         "media":{"status":"READY","mediaType":"application/x-fictionbook+xml","pagesCount":0,"mediaProfile":"EPUB"},
         "files":[]}
        """#
        let dto = try ServerJSON.decoder.decode(ServerBookDTO.self, from: Data(json.utf8))
        let book = dto.remoteBook(baseURL: URL(string: "http://server:7080")!).book
        #expect(book.genres.map(\.id) == ["genre_scifi"])
        #expect(book.server?.tags == ["sf_social", "sf"])
    }
}
