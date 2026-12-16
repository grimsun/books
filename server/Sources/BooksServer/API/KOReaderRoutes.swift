import Foundation
import Hummingbird

/// The KOReader sync protocol (koreader-sync-server), used by KOReader and Readest.
/// Point the reader's custom sync server at `http://host:7080/koreader` and sign in with your
/// books-server username and password; KOReader sends `md5(password)`, which the server checks.
///
/// Documents are named by KOReader's partial MD5. When one matches a book in the library, the
/// percentage also updates that book's progress for the app (KOReader's XPointers can't become
/// Readium locators, so the app jumps to the percentage instead).
enum KOReaderRoutes {
    static let mediaType = "application/vnd.koreader.v1+json"

    struct ProgressBody: Decodable {
        let document: String?
        let progress: String?
        let percentage: Double?
        let device: String?
        let device_id: String?
    }

    static func add(to router: Router<BooksContext>, services: ServerServices) {
        let group = router.group("koreader").add(middleware: KOReaderAuth(authenticator: services.authenticator))
        let store = services.store

        router.post("koreader/users/create") { _, _ -> Response in
            json(.forbidden, ["code": 2005, "message": "Accounts are created on the server: books-server add-user"])
        }
        group.get("users/auth") { _, _ in json(.ok, ["authorized": "OK"]) }

        group.put("syncs/progress") { request, context -> Response in
            let user = try context.requireUser()
            guard let body = try? await request.decode(as: ProgressBody.self, context: context),
                  let document = body.document, !document.isEmpty, let progress = body.progress,
                  let percentage = body.percentage, let device = body.device else {
                return json(.forbidden, ["code": 2003, "message": "Invalid request"])
            }
            let timestamp = Int64(Date().timeIntervalSince1970)
            let position = KOReaderPosition(document: document, progress: progress, percentage: min(max(percentage, 0), 1),
                                            device: device, deviceID: body.device_id ?? "", timestamp: timestamp)
            try await store.saveKOReaderPosition(position, userID: user.id)

            if let book = try await store.book(koreaderHash: document) {
                let existing = try await store.position(bookID: book.id, userID: user.id)
                if existing.map({ $0.modified.timeIntervalSince1970 < Double(timestamp) }) ?? true {
                    try await store.savePosition(ReadingPosition(
                        bookID: book.id, userID: user.id, locator: nil, progression: position.percentage,
                        completed: position.percentage >= 0.999, deviceID: position.deviceID, deviceName: device,
                        modified: Date(timeIntervalSince1970: Double(timestamp))))
                }
            }
            return json(.ok, ["document": document, "timestamp": timestamp])
        }

        group.get("syncs/progress/:document") { _, context -> Response in
            let user = try context.requireUser()
            let document = try context.parameters.require("document")
            guard let position = try await store.koreaderPosition(document: document, userID: user.id) else {
                return json(.ok, [String: Any]())
            }
            return json(.ok, [
                "document": position.document, "progress": position.progress, "percentage": position.percentage,
                "device": position.device, "device_id": position.deviceID, "timestamp": position.timestamp,
            ])
        }
    }

    static func json(_ status: HTTPResponse.Status, _ object: [String: Any]) -> Response {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return Response(status: status, headers: [.contentType: mediaType], body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }
}

/// KOReader's `x-auth-user` / `x-auth-key` headers.
struct KOReaderAuth: RouterMiddleware {
    typealias Context = BooksContext
    let authenticator: Authenticator

    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        var context = context
        if let username = request.headers[.koreaderUser], let key = request.headers[.koreaderKey] {
            context.user = try await authenticator.user(koreaderUser: username, key: key)
        }
        guard context.user != nil else {
            return KOReaderRoutes.json(.unauthorized, ["code": 2001, "message": "Unauthorized"])
        }
        return try await next(request, context)
    }
}
