import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BooksServer

@Suite struct OPDSTests {
    let auth: HTTPFields = [.authorization: TestServer.basic]

    @Test func catalogNavigatesToPublicationsWithAcquisitionAndProgressionLinks() async throws {
        let server = try await TestServer.make()
        try await server.test { client in
            try await client.execute(uri: "/opds/v2/catalog", method: .get) { response in
                #expect(response.status == .unauthorized)
                #expect(response.headers[.wwwAuthenticate]?.hasPrefix("Basic") == true)
            }
            try await client.execute(uri: "/opds/v2/catalog", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "application/opds+json")
                let navigation = response.object["navigation"] as? [[String: Any]] ?? []
                #expect(navigation.compactMap { $0["title"] as? String } == ["Recently added", "Continue reading", "All books"])
                let links = response.object["links"] as? [[String: Any]] ?? []
                #expect(links.contains { $0["rel"] as? String == "search" && $0["templated"] as? Bool == true })
            }
            try await client.execute(uri: "/opds/v2/books", method: .get, headers: auth) { response in
                let metadata = response.object["metadata"] as? [String: Any]
                #expect(metadata?["numberOfItems"] as? Int == 3)
                let publications = response.object["publications"] as? [[String: Any]] ?? []
                let fb2 = try #require(publications.first {
                    ($0["metadata"] as? [String: Any])?["title"] as? String == "Гении и аутсайдеры"
                })
                let meta = fb2["metadata"] as? [String: Any]
                #expect(meta?["@type"] as? String == "http://schema.org/Book")
                #expect(meta?["identifier"] as? String == "urn:isbn:9785916570011")
                #expect(((meta?["belongsTo"] as? [String: Any])?["series"] as? [[String: Any]])?.first?["name"] as? String == "Сбербанк")
                let links = fb2["links"] as? [[String: Any]] ?? []
                let acquisitions = links.filter { $0["rel"] as? String == "http://opds-spec.org/acquisition" }
                #expect(acquisitions.compactMap { $0["type"] as? String } == ["application/x-fictionbook+xml", "application/epub+zip"])
                #expect(links.contains { $0["rel"] as? String == "http://www.cantook.com/api/progression" })
                #expect(((fb2["images"] as? [[String: Any]])?.first?["href"] as? String)?.hasSuffix("/thumbnail") == true)
            }
            try await client.execute(uri: "/opds/v2/search?query=dune", method: .get, headers: auth) { response in
                let publications = response.object["publications"] as? [[String: Any]] ?? []
                #expect(publications.count == 1)
                let links = response.object["links"] as? [[String: Any]] ?? []
                #expect(links.first { $0["rel"] as? String == "self" }?["href"] as? String == "/opds/v2/search?query=dune")
            }
        }
    }
}

@Suite struct OPDS1Tests {
    let auth: HTTPFields = [.authorization: TestServer.basic]

    @Test func atomFeedsAreWellFormedAndListOriginalsFirst() async throws {
        let server = try await TestServer.make()
        try await server.test { client in
            try await client.execute(uri: "/opds/v1.2/catalog", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType]?.contains("kind=navigation") == true)
                let feed = try XMLTree.parse(Data(buffer: response.body))
                #expect(feed.name == "feed")
                #expect(feed.children("entry").map { $0.child("title")?.text } == ["Recently added", "Continue reading", "All books"])
                #expect(feed.children("link").contains { $0.attribute("rel") == "search" })
            }
            try await client.execute(uri: "/opds/v1.2/books", method: .get, headers: auth) { response in
                #expect(response.headers[.contentType]?.contains("kind=acquisition") == true)
                let feed = try XMLTree.parse(Data(buffer: response.body))
                #expect(feed.child("totalResults")?.text == "3")
                let entry = try #require(feed.children("entry").first { $0.child("title")?.text == "Гении и аутсайдеры" })
                #expect(entry.child("author")?.child("name")?.text == "Малкольм Гладуэлл")
                let acquisitions = entry.children("link").filter { $0.attribute("rel") == "http://opds-spec.org/acquisition" }
                #expect(acquisitions.compactMap { $0.attribute("type") } == ["application/x-fictionbook+xml", "application/epub+zip"])
                #expect(entry.children("link").contains { $0.attribute("rel") == "http://opds-spec.org/image/thumbnail" })
            }
            try await client.execute(uri: "/opds/v1.2/search?q=%D0%B3%D0%B5%D0%BD%D0%B8%D0%B8", method: .get, headers: auth) { response in
                let feed = try XMLTree.parse(Data(buffer: response.body))
                #expect(feed.children("entry").count == 1)
            }
            try await client.execute(uri: "/opds/v1.2/search.xml", method: .get, headers: auth) { response in
                #expect(response.text.contains("template=\"/opds/v1.2/search?q={searchTerms}\""))
            }
        }
    }

    @Test func controlCharactersInMetadataAreDropped() {
        #expect(OPDS1Routes.xml("Title\u{01}\u{0B} & <more>") == "Title &amp; &lt;more&gt;")
    }
}

@Suite struct KOReaderSyncTests {
    let headers: HTTPFields = [.koreaderUser: "vlad", .koreaderKey: KOReaderHash.userKey(forPassword: "correct horse"),
                               .contentType: "application/json"]

    @Test func authAndProgressRoundTrip() async throws {
        let server = try await TestServer.make()
        try await server.test { client in
            try await client.execute(uri: "/koreader/users/auth", method: .get, headers: headers) { response in
                #expect(response.status == .ok)
                #expect(response.object["authorized"] as? String == "OK")
            }
            var wrong = headers
            wrong[.koreaderKey] = KOReaderHash.userKey(forPassword: "nope")
            try await client.execute(uri: "/koreader/users/auth", method: .get, headers: wrong) { response in
                #expect(response.status == .unauthorized)
                #expect(response.object["code"] as? Int == 2001)
            }
            try await client.execute(uri: "/koreader/users/create", method: .post,
                                     body: ByteBuffer(string: #"{"username":"x","password":"y"}"#)) { response in
                #expect(response.status == .forbidden)
            }
            try await client.execute(uri: "/koreader/syncs/progress/unknowndoc", method: .get, headers: headers) { response in
                #expect(response.status == .ok)
                #expect(response.text == "{}")
            }
            let body = #"{"document":"unknowndoc","progress":"/body/DocFragment[3]/body/p[7]/text().0","percentage":0.37,"device":"Kindle","device_id":"K1"}"#
            try await client.execute(uri: "/koreader/syncs/progress", method: .put, headers: headers, body: ByteBuffer(string: body)) { response in
                #expect(response.status == .ok)
                #expect(response.object["document"] as? String == "unknowndoc")
                #expect(response.object["timestamp"] as? Int != nil)
            }
            try await client.execute(uri: "/koreader/syncs/progress/unknowndoc", method: .get, headers: headers) { response in
                #expect(response.object["progress"] as? String == "/body/DocFragment[3]/body/p[7]/text().0")
                #expect(response.object["percentage"] as? Double == 0.37)
                #expect(response.object["device"] as? String == "Kindle")
                #expect(response.object["device_id"] as? String == "K1")
            }
            try await client.execute(uri: "/koreader/syncs/progress", method: .put, headers: headers,
                                     body: ByteBuffer(string: #"{"document":"x"}"#)) { response in
                #expect(response.status == .forbidden)
                #expect(response.object["code"] as? Int == 2003)
            }
        }
    }

    @Test func koreaderProgressOnALibraryBookReachesTheApp() async throws {
        let server = try await TestServer.make()
        let id = try await server.bookID(titled: "dune")
        let hash = try #require(try await server.services.store.book(id: id)).koreaderHash
        try await server.test { client in
            let body = #"{"document":"\#(hash)","progress":"/body/p[1]","percentage":0.61,"device":"Kindle","device_id":"K1"}"#
            try await client.execute(uri: "/koreader/syncs/progress", method: .put, headers: headers, body: ByteBuffer(string: body)) { response in
                #expect(response.status == .ok)
            }
            try await client.execute(uri: "/api/v1/books/\(id)", method: .get, headers: [.authorization: TestServer.basic]) { response in
                let progress = response.object["readProgress"] as? [String: Any]
                #expect(progress?["totalProgression"] as? Double == 0.61)
                #expect(progress?["deviceName"] as? String == "Kindle")
            }
            // No Readium locator for a KOReader position: the app opens at the percentage instead.
            try await client.execute(uri: "/api/v1/books/\(id)/progression", method: .get, headers: [.authorization: TestServer.basic]) { response in
                #expect(response.status == .notFound)
            }
        }
    }
}
