#if canImport(Security)
import Foundation
import Security

/// Keeps the home server session in the Keychain, readable after first unlock (so syncing works
/// in the background) and never synced to other devices.
nonisolated final class KeychainSessionStore: BooksServerSessionStore, @unchecked Sendable {
    private let service: String
    private let account = "session"
    private let lock = NSLock()

    init(service: String = "lab.BookFlowApp.books-server") {
        self.service = service
    }

    func load() -> BooksServerSession? {
        lock.withLock {
            var query = baseQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
            return try? JSONDecoder().decode(BooksServerSession.self, from: data)
        }
    }

    func save(_ session: BooksServerSession?) {
        lock.withLock {
            SecItemDelete(baseQuery as CFDictionary)
            guard let session, let data = try? JSONEncoder().encode(session) else { return }
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
#endif
