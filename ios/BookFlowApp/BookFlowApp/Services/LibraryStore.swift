import Foundation
import Observation

/// The app's single in-memory copy of the reading library.
///
/// Screens read from this store instead of fetching the library themselves, and writes
/// patch the loaded items in place, so a save never triggers a full reload anywhere.
@Observable
@MainActor
final class LibraryStore {
    private(set) var items: [LibraryItem] = [] {
        didSet { rebuildIndexes() }
    }
    private(set) var hasLoaded = false
    private(set) var loadError: String?

    @ObservationIgnored private let repository: any LibraryRepository
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private var indexByID: [String: Int] = [:]
    private var itemsByShelf: [Shelf: [LibraryItem]] = [:]

    init(repository: any LibraryRepository) {
        self.repository = repository
    }

    var isLoading: Bool { !hasLoaded && loadError == nil }

    func item(id: String) -> LibraryItem? {
        indexByID[id].map { items[$0] }
    }

    func items(on shelf: Shelf?) -> [LibraryItem] {
        guard let shelf else { return items }
        return itemsByShelf[shelf] ?? []
    }

    /// Loads the library once; concurrent callers share the same request. Call again to retry after an error.
    func load() async {
        guard !hasLoaded else { return }
        if let loadTask { return await loadTask.value }
        let task = Task {
            loadError = nil
            do {
                items = try await repository.fetchLibrary(shelf: nil)
                hasLoaded = true
            } catch {
                loadError = error.localizedDescription
            }
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    func save(_ book: Book, shelf: Shelf, owned: Bool) async throws {
        // Load first so a slower initial fetch cannot overwrite this write.
        await load()
        apply(try await repository.upsertLibraryItem(book: book, shelf: shelf, owned: owned))
    }

    func updateProgress(bookID: String, progress: ReadingProgress) async throws {
        await load()
        apply(try await repository.updateProgress(bookID: bookID, progress: progress))
    }

    func remove(bookID: String) async throws {
        await load()
        try await repository.removeLibraryItem(bookID: bookID)
        if let index = indexByID[bookID] { items.remove(at: index) }
    }

    private func apply(_ item: LibraryItem) {
        guard hasLoaded else { return }
        if let index = indexByID[item.id] {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
    }

    private func rebuildIndexes() {
        indexByID = Dictionary(items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        itemsByShelf = Dictionary(grouping: items, by: \.shelf)
    }
}
