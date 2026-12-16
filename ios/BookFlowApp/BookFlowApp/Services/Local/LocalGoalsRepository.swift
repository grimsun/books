import Foundation

/// This year's reading goal: the target lives in UserDefaults, and the count is the library's
/// books that moved to Finished during the year.
@MainActor
final class LocalGoalsRepository: GoalsRepository {
    static let defaultTarget = 12

    private let defaults: UserDefaults
    private let library: any LibraryRepository
    private let calendar: Calendar
    private let now: () -> Date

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
        let completed = finished.filter { item in
            item.finishedAt.map { calendar.component(.year, from: $0) == year } ?? false
        }.count
        return ReadingGoal(year: year, booksTarget: target(for: year), booksCompleted: completed)
    }

    func updateTarget(_ booksTarget: Int) async throws -> ReadingGoal {
        let year = calendar.component(.year, from: now())
        defaults.set(max(1, booksTarget), forKey: Self.key(for: year))
        return try await fetchCurrentGoal()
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
