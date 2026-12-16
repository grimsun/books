import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Shared HTTP stubbing for client tests.

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// Answers requests for one unique host, so tests can run in parallel.
struct StubServer {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, String)
    let host = "stub-\(UUID().uuidString.lowercased()).test"

    init(handler: @escaping Handler) {
        StubURLProtocolByHost.register(handler, for: host)
    }

    var baseURL: URL { URL(string: "http://\(host):7080")! }

    func urlSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocolByHost.self]
        return URLSession(configuration: configuration)
    }
}

final class StubURLProtocolByHost: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: StubServer.Handler] = [:]

    static func register(_ handler: @escaping StubServer.Handler, for host: String) {
        lock.withLock { handlers[host] = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.withLock { handlers[request.url?.host ?? ""] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.lock.withLock { Self.handlers[request.url?.host ?? ""] }
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream { request.httpBody = Data(reading: stream) }
        do {
            let (status, body) = try handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

extension Data {
    init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            append(buffer, count: read)
        }
    }
}

extension URLRequest {
    var jsonBody: [String: Any]? {
        httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
