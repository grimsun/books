import Foundation

/// This year's reading goal: the target lives in UserDefaults, and the count is the books that moved to
/// Finished this year, in the library on this device and, when signed in, on the home library.
@MainActor
final class LocalGoalsRepository: GoalsRepository {
    static let defaultTarget = 12

    private let defaults: UserDefaults
    private let library: any LibraryRepository
    private let calendar: Calendar
    private let now: () -> Date
    /// Set while signed in to the home library, so books finished there (or in KOReader) count too.
    var homeLibrary: (any HomeLibrary)?

    init(defaults: UserDefaults, library: any LibraryRepository, calendar: Calendar = .current,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.library = library
        self.calendar = calendar
        self.now = now
    }

    func fetchCurrentGoal() async throws -> ReadingGoal {
        let year = calendar.component(.year, from: now())
        let finished = try await library.fetchLibrary(shelf: .finished)
        var completed = Set(finished.filter { item in
            item.finishedAt.map { calendar.component(.year, from: $0) == year } ?? false
        }.map(\.book.id))
        completed.formUnion(await homeLibraryBooksFinished(in: year))
        return ReadingGoal(year: year, booksTarget: target(for: year), booksCompleted: completed.count)
    }

    func updateTarget(_ booksTarget: Int) async throws -> ReadingGoal {
        let year = calendar.component(.year, from: now())
        defaults.set(max(1, booksTarget), forKey: Self.key(for: year))
        return try await fetchCurrentGoal()
    }

    /// Ids of home-library books marked read during `year`. Empty when signed out or unreachable:
    /// the goal then shows the device's count rather than an error.
    private func homeLibraryBooksFinished(in year: Int) async -> Set<String> {
        guard let homeLibrary, homeLibrary.isSignedIn else { return [] }
        var query = ServerBookQuery(readStatus: .read, sort: .lastRead, ascending: false, size: 100)
        var ids: Set<String> = []
        for _ in 0..<20 {
            guard let page = try? await homeLibrary.books(query) else { break }
            var reachedEarlierYears = false
            for remote in page.items {
                guard let progress = remote.progress, progress.completed else { continue }
                let readYear = calendar.component(.year, from: progress.readDate)
                if readYear == year { ids.insert(remote.book.id) }
                if readYear < year { reachedEarlierYears = true }
            }
            if reachedEarlierYears || page.isLast || page.items.isEmpty { break }
            query.page += 1
        }
        return ids
    }

    /// A year without its own target starts from last year's, so the goal carries over on January 1.
    private func target(for year: Int) -> Int {
        for candidate in [year, year - 1] {
            let value = defaults.integer(forKey: Self.key(for: candidate))
            if value > 0 { return value }
        }
        return Self.defaultTarget
    }

    private static func key(for year: Int) -> String { "goals.target.\(year)" }
}
