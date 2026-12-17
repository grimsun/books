import Foundation
import Hummingbird

/// Highlights and notes, synced between devices.
///
/// - `GET /api/v1/books/{id}/annotations[?since=]` and `GET /api/v1/annotations[?since=]` list them. Without
///   `since`, live ones only; with the `serverTime` of an earlier answer, everything changed since,
///   deletions included (`deleted: true`, no locator).
/// - `PUT /api/v1/books/{id}/annotations/{annotationID}` creates or replaces one. The client picks the id
///   (a UUID), so it can create annotations offline. A write older than what's stored gets 409 with the stored one.
/// - `DELETE /api/v1/books/{id}/annotations/{annotationID}[?modified=]` leaves a tombstone.
/// - `GET /api/v1/books/{id}/annotations/export.md` downloads the book's highlights and notes as Markdown.
enum AnnotationRoutes {
    static func add(to router: Router<BooksContext>, services: ServerServices) {
        let api = router.group("api").add(middleware: RequireUser(authenticator: services.authenticator))
        let store = services.store

        api.get("v1/annotations") { request, context -> AnnotationListDTO in
            let user = try context.requireUser()
            let result = try await store.annotations(bookID: nil, userID: user.id, since: try since(request))
            return AnnotationListDTO(result)
        }
        api.get("v1/books/:bookID/annotations") { request, context -> AnnotationListDTO in
            let user = try context.requireUser()
            let book = try await APIRoutes.requireBook(context, store)
            let result = try await store.annotations(bookID: book.id, userID: user.id, since: try since(request))
            return AnnotationListDTO(result)
        }
        api.get("v1/books/:bookID/annotations/export.md") { _, context -> Response in
            let user = try context.requireUser()
            let book = try await APIRoutes.requireBook(context, store)
            let annotations = try await store.annotations(bookID: book.id, userID: user.id, since: nil).annotations
            let name = (book.metadata.title.isEmpty ? "Highlights" : book.metadata.title) + " - highlights.md"
            return Response(status: .ok,
                            headers: [.contentType: "text/markdown; charset=utf-8", .contentDisposition: FileResponse.attachment(name)],
                            body: .init(byteBuffer: ByteBuffer(string: markdown(book: book, annotations: annotations))))
        }
        api.put("v1/books/:bookID/annotations/:annotationID") { request, context -> Response in
            let user = try context.requireUser()
            let book = try await APIRoutes.requireBook(context, store)
            let id = try annotationID(context)
            let body = try await request.decode(as: AnnotationBody.self, context: context)
            guard case .object = body.locator, body.locator["href"]?.string != nil else {
                throw HTTPError(.badRequest, message: "locator must be a Readium Locator with an href")
            }
            guard (body.note?.count ?? 0) <= 20_000 else { throw HTTPError(.badRequest, message: "note is too long") }
            let modified = body.modified ?? Date()
            let existing = try await store.annotation(id: id, userID: user.id)
            if let existing {
                guard existing.bookID == book.id else { throw HTTPError(.conflict, message: "This id belongs to another book") }
                if existing.modified.timeIntervalSince(modified) > 0.001 {
                    return try conflict(existing, context)
                }
            }
            let locations = body.locator["locations"]
            let progression = min(max(locations?["totalProgression"]?.double ?? locations?["progression"]?.double ?? 0, 0), 1)
            let saved = try await store.saveAnnotation(Annotation(
                id: id, userID: user.id, bookID: book.id, locator: try JSONEncoder().encode(body.locator),
                progression: progression, style: body.style, color: body.color, note: body.note,
                created: existing?.created ?? body.created ?? modified, modified: modified, deleted: false,
                deviceID: body.device?.id, deviceName: body.device?.name, serverUpdated: Date()))
            return try json(AnnotationDTO(saved), status: .ok, context)
        }
        api.delete("v1/books/:bookID/annotations/:annotationID") { request, context -> Response in
            let user = try context.requireUser()
            let book = try await APIRoutes.requireBook(context, store)
            let id = try annotationID(context)
            let modified = try date(request.uri.queryParameters.get("modified").map { String($0) }, name: "modified") ?? Date()
            guard var existing = try await store.annotation(id: id, userID: user.id), existing.bookID == book.id else {
                return Response(status: .noContent)
            }
            if existing.modified.timeIntervalSince(modified) > 0.001 { return try conflict(existing, context) }
            if !existing.deleted {
                existing.locator = nil
                existing.note = nil
                existing.deleted = true
                existing.modified = modified
                try await store.saveAnnotation(existing)
            }
            return Response(status: .noContent)
        }
    }

    /// Title and authors, then each highlight as a quote under its chapter, with its note below.
    static func markdown(book: Book, annotations: [Annotation]) -> String {
        var lines = ["# \(book.metadata.title)"]
        if !book.metadata.authors.isEmpty { lines.append(contentsOf: ["", "*\(book.metadata.authors.joined(separator: ", "))*"]) }
        var chapter: String?
        for annotation in annotations {
            let locator = annotation.locator.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            let title = locator?["title"]?.string
            if let title, title != chapter {
                lines.append(contentsOf: ["", "## \(title)"])
                chapter = title
            }
            let text = locator?["text"]?["highlight"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            lines.append("")
            if !text.isEmpty {
                lines.append(contentsOf: text.components(separatedBy: .newlines).map { "> " + $0 })
            }
            if let note = annotation.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                if !text.isEmpty { lines.append("") }
                lines.append(note)
            }
        }
        if annotations.isEmpty { lines.append(contentsOf: ["", "No highlights yet."]) }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func since(_ request: Request) throws -> Date? {
        try date(request.uri.queryParameters.get("since").map { String($0) }, name: "since")
    }

    private static func date(_ text: String?, name: String) throws -> Date? {
        guard let text else { return nil }
        guard let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text)) else {
            throw HTTPError(.badRequest, message: "\(name) must be an ISO 8601 date")
        }
        return date
    }

    private static func annotationID(_ context: BooksContext) throws -> String {
        let id = try context.parameters.require("annotationID")
        guard (1...64).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw HTTPError(.badRequest, message: "Annotation ids are 1-64 letters, digits, - or _")
        }
        return id
    }

    private static func conflict(_ existing: Annotation, _ context: BooksContext) throws -> Response {
        try json(AnnotationDTO(existing), status: .conflict, context)
    }

    private static func json(_ value: some Encodable, status: HTTPResponse.Status, _ context: BooksContext) throws -> Response {
        let data = try context.responseEncoder.encode(value)
        return Response(status: status, headers: [.contentType: "application/json"],
                        body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }
}

struct AnnotationBody: Decodable {
    let locator: JSONValue
    let style: String?
    let color: String?
    let note: String?
    let created: Date?
    let modified: Date?
    let device: ProgressionDTO.Device?
}

struct AnnotationDTO: Codable, ResponseEncodable, Sendable {
    let id: String
    let bookId: String
    let locator: JSONValue?
    let style: String?
    let color: String?
    let note: String?
    let created: Date
    let modified: Date
    let deleted: Bool
    let device: ProgressionDTO.Device?

    init(_ annotation: Annotation) {
        id = annotation.id
        bookId = annotation.bookID
        locator = annotation.locator.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        style = annotation.style
        color = annotation.color
        note = annotation.note
        created = annotation.created
        modified = annotation.modified
        deleted = annotation.deleted
        device = annotation.deviceID == nil && annotation.deviceName == nil
            ? nil : ProgressionDTO.Device(id: annotation.deviceID, name: annotation.deviceName)
    }
}

struct AnnotationListDTO: ResponseEncodable {
    let annotations: [AnnotationDTO]
    /// Pass back as `since` to get only what changes after this answer.
    let serverTime: Date

    init(_ result: (annotations: [Annotation], serverTime: Date)) {
        annotations = result.annotations.map(AnnotationDTO.init)
        // A millisecond early, so rounding in the JSON date can only repeat an annotation, never skip one.
        serverTime = result.serverTime.addingTimeInterval(-0.001)
    }
}
