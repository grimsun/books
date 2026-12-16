import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Extra headers for cover requests to particular servers, such as the home server's session token.
/// The books server client registers itself after sign-in and clears itself on sign-out.
nonisolated final class CoverRequestHeaders: @unchecked Sendable {
    static let shared = CoverRequestHeaders()

    private let lock = NSLock()
    private var headersByOrigin: [String: [String: String]] = [:]

    func set(_ headers: [String: String]?, for baseURL: URL) {
        guard let origin = Self.origin(of: baseURL) else { return }
        lock.withLock { headersByOrigin[origin] = headers }
    }

    func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        guard let origin = Self.origin(of: url) else { return request }
        let headers = lock.withLock { headersByOrigin[origin] } ?? [:]
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
}
