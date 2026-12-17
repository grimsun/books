import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BooksServer

@Suite struct AnnotationTests {
    let auth: HTTPFields = [.authorization: TestServer.basic]

    private func body(href: String = "chapter2.xhtml", progression: Double = 0.4, note: String? = "Remember this",
                      color: String = "yellow", modified: String = "2026-12-16T10:00:00.250Z") -> ByteBuffer {
        let note = note.map { "\"\($0)\"" } ?? "null"
        return ByteBuffer(string: """
        {"locator":{"href":"\(href)","type":"application/xhtml+xml",
                    "locations":{"progression":0.1,"totalProgression":\(progression)},
                    "text":{"highlight":"The spice must flow"}},
         "style":"highlight","color":"\(color)","note":\(note),
         "created":"2026-12-16T09:00:00Z","modified":"\(modified)","device":{"id":"ipad-1","name":"iPad Pro"}}
        """)
    }

    @Test func createListUpdateAndDeleteSyncIncrementally() async throws {
        let server = try await TestServer.make()
        let id = try await server.bookID(titled: "dune")
        try await server.test { client in
            let base = "/api/v1/books/\(id)/annotations"
            var serverTime = ""
            try await client.execute(uri: base, method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                #expect((response.object["annotations"] as? [Any])?.isEmpty == true)
                serverTime = try #require(response.object["serverTime"] as? String)
            }
            try await client.execute(uri: "\(base)/A-1", method: .put, headers: auth, body: body()) { response in
                #expect(response.status == .ok)
                #expect(response.object["id"] as? String == "A-1")
                #expect(response.object["bookId"] as? String == id)
                #expect(response.object["created"] as? String == "2026-12-16T09:00:00.000Z")
                #expect(response.object["modified"] as? String == "2026-12-16T10:00:00.250Z")
            }
            try await client.execute(uri: "\(base)/b2", method: .put, headers: auth,
                                     body: body(progression: 0.1, note: nil, color: "green")) { response in
                #expect(response.status == .ok)
            }

            // Listed in reading order, and the locator comes back as sent.
            try await client.execute(uri: base, method: .get, headers: auth) { response in
                let list = response.object["annotations"] as? [[String: Any]] ?? []
                #expect(list.map { $0["id"] as? String } == ["b2", "A-1"])
                let locator = list.last?["locator"] as? [String: Any]
                #expect((locator?["text"] as? [String: Any])?["highlight"] as? String == "The spice must flow")
                #expect(list.last?["note"] as? String == "Remember this")
                #expect((list.last?["device"] as? [String: Any])?["name"] as? String == "iPad Pro")
            }

            // A stale write is refused with what the server has.
            try await client.execute(uri: "\(base)/A-1", method: .put, headers: auth,
                                     body: body(note: "older", modified: "2026-12-16T08:00:00Z")) { response in
                #expect(response.status == .conflict)
                #expect(response.object["note"] as? String == "Remember this")
            }

            // Pull what changed since the first answer, then delete one and pull again.
            try await client.execute(uri: "\(base)?since=\(serverTime)", method: .get, headers: auth) { response in
                #expect((response.object["annotations"] as? [Any])?.count == 2)
                serverTime = try #require(response.object["serverTime"] as? String)
            }
            try await client.execute(uri: "\(base)?since=\(serverTime)", method: .get, headers: auth) { response in
                #expect((response.object["annotations"] as? [Any])?.isEmpty == true)
            }
            try await client.execute(uri: "\(base)/b2?modified=2026-12-16T11:00:00Z", method: .delete, headers: auth) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "\(base)?since=\(serverTime)", method: .get, headers: auth) { response in
                let list = response.object["annotations"] as? [[String: Any]] ?? []
                #expect(list.count == 1)
                #expect(list.first?["id"] as? String == "b2")
                #expect(list.first?["deleted"] as? Bool == true)
                #expect(list.first?["locator"] == nil || list.first?["locator"] is NSNull)
            }
            try await client.execute(uri: base, method: .get, headers: auth) { response in
                let list = response.object["annotations"] as? [[String: Any]] ?? []
                #expect(list.map { $0["id"] as? String } == ["A-1"])
            }
            try await client.execute(uri: "/api/v1/annotations", method: .get, headers: auth) { response in
                let list = response.object["annotations"] as? [[String: Any]] ?? []
                #expect(list.map { $0["id"] as? String } == ["A-1"])
            }
            // Deleting again, or something that never existed, is fine.
            try await client.execute(uri: "\(base)/b2", method: .delete, headers: auth) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "\(base)/nope", method: .delete, headers: auth) { response in
                #expect(response.status == .noContent)
            }
        }
    }

    @Test func exportsHighlightsAsMarkdown() async throws {
        let server = try await TestServer.make()
        let id = try await server.bookID(titled: "dune")
        try await server.test { client in
            try await client.execute(uri: "/api/v1/books/\(id)/annotations/A", method: .put, headers: auth,
                                     body: body(progression: 0.2, note: "First thought")) { _ in }
            try await client.execute(uri: "/api/v1/books/\(id)/annotations/export.md", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "text/markdown; charset=utf-8")
                #expect(response.headers[.contentDisposition]?.contains("highlights.md") == true)
                #expect(response.text == "# Dune\n\n*Frank Herbert*\n\n> The spice must flow\n\nFirst thought\n")
            }
        }
    }

    @Test func rejectsBadInputAndOtherBooksIDs() async throws {
        let server = try await TestServer.make()
        let dune = try await server.bookID(titled: "dune")
        let other = try await server.bookID(titled: "nations")
        try await server.test { client in
            try await client.execute(uri: "/api/v1/books/\(dune)/annotations/has%20space", method: .put, headers: auth,
                                     body: body()) { response in
                #expect(response.status == .badRequest)
            }
            try await client.execute(uri: "/api/v1/books/\(dune)/annotations/x", method: .put, headers: auth,
                                     body: ByteBuffer(string: #"{"locator":{"type":"text/html"}}"#)) { response in
                #expect(response.status == .badRequest)
            }
            try await client.execute(uri: "/api/v1/books/\(dune)/annotations?since=yesterday", method: .get, headers: auth) { response in
                #expect(response.status == .badRequest)
            }
            try await client.execute(uri: "/api/v1/books/\(dune)/annotations/shared", method: .put, headers: auth,
                                     body: body()) { response in
                #expect(response.status == .ok)
            }
            try await client.execute(uri: "/api/v1/books/\(other)/annotations/shared", method: .put, headers: auth,
                                     body: body(modified: "2026-12-17T10:00:00Z")) { response in
                #expect(response.status == .conflict)
            }
            try await client.execute(uri: "/api/v1/books/missing/annotations", method: .get, headers: auth) { response in
                #expect(response.status == .notFound)
            }
            try await client.execute(uri: "/api/v1/annotations", method: .get) { response in
                #expect(response.status == .unauthorized)
            }
        }
    }
}
