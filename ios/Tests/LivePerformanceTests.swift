import Foundation
import Testing
@testable import BookflowCore

/// Timings against the real Open Library, for PERFORMANCE.md. Opt in with BOOKFLOW_LIVE_TESTS=1.
@MainActor
struct LivePerformanceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOKFLOW_LIVE_TESTS"] == "1"))
    func recommendationsAndASearchTypedWhileTheyLoad() async throws {
        let books = OpenLibraryBooksRepository()
        let profile = MockProfileRepository()
        try await profile.updatePreferences(UserPreferenceProfile(
            favoriteGenres: [Genre(id: "genre_fantasy", name: "Fantasy"), Genre(id: "genre_scifi", name: "Science Fiction"),
                             Genre(id: "genre_mystery", name: "Mystery")],
            favoriteAuthors: [Author(id: "/authors/OL31574A", name: "Ursula K. Le Guin"), Author(id: "/authors/OL1311837A", name: "Haruki Murakami")],
            dislikedGenres: [], readingPace: .moderate))
        let library = LocalLibraryRepository(seedItems: [
            LibraryItem(book: TestBooks.make("a", title: "Kindred", author: Author(id: "x1", name: "Octavia E. Butler")), shelf: .reading, owned: true),
            LibraryItem(book: TestBooks.make("b", title: "Life of Pi", author: Author(id: "x2", name: "Yann Martel")), shelf: .reading, owned: true)
        ])
        let repository = OpenLibraryRecommendationsRepository(discovery: books, profile: profile, library: library)

        let start = ContinuousClock.now
        let recommendations = Task { try await repository.fetchRecommendations() }
        try await Task.sleep(for: .milliseconds(500))
        let searchStart = ContinuousClock.now
        let results = try await books.searchBooks(query: "Dune Frank Herbert")
        let searchTime = ContinuousClock.now - searchStart
        let picks = try await recommendations.value
        let total = ContinuousClock.now - start
        print("PERF recommendations=\(total) picks=\(picks.count) searchDuringLoad=\(searchTime) results=\(results.count)")
        #expect(!picks.isEmpty)
        #expect(!results.isEmpty)
    }
}
