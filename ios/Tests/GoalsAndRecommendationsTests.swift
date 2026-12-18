import Foundation
import Testing
@testable import BookflowCore

@MainActor
struct GoalsTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func defaults() -> UserDefaults {
        let suite = "GoalsTests.\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    @Test func movingToFinishedRecordsTheDateAndLeavingClearsIt() async throws {
        let library = LocalLibraryRepository()
        let book = TestBooks.make("a", title: "A")
        #expect(try await library.upsertLibraryItem(book: book, shelf: .reading, owned: true).finishedAt == nil)
        let finished = try await library.upsertLibraryItem(book: book, shelf: .finished, owned: true)
        let stamp = try #require(finished.finishedAt)
        // Saving again on the same shelf keeps the original date.
        #expect(try await library.upsertLibraryItem(book: book, shelf: .finished, owned: false).finishedAt == stamp)
        #expect(try await library.upsertLibraryItem(book: book, shelf: .reading, owned: true).finishedAt == nil)
        #expect(try await library.upsertLibraryItem(book: TestBooks.make("b", title: "B"), shelf: .finished, owned: true).finishedAt != nil)
    }

    @Test func libraryItemsSavedBeforeFinishedAtStillDecode() throws {
        let item = LibraryItem(book: TestBooks.make("a", title: "A"), shelf: .finished, owned: true)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        json.removeValue(forKey: "finishedAt")
        let decoded = try JSONDecoder().decode(LibraryItem.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.finishedAt == nil)
        #expect(decoded.shelf == .finished)
    }

    @Test func countsBooksFinishedThisYearAgainstTheTarget() async throws {
        let items = [
            LibraryItem(book: TestBooks.make("a", title: "A"), shelf: .finished, owned: true, finishedAt: date(2026, 2, 1)),
            LibraryItem(book: TestBooks.make("b", title: "B"), shelf: .finished, owned: true, finishedAt: date(2026, 11, 30)),
            LibraryItem(book: TestBooks.make("c", title: "C"), shelf: .finished, owned: true, finishedAt: date(2025, 12, 31)),
            LibraryItem(book: TestBooks.make("d", title: "D"), shelf: .finished, owned: true),
            LibraryItem(book: TestBooks.make("e", title: "E"), shelf: .reading, owned: true)
        ]
        let defaults = defaults()
        let goals = LocalGoalsRepository(defaults: defaults, library: LocalLibraryRepository(seedItems: items),
                                         calendar: calendar, now: { date(2026, 12, 15) })
        #expect(try await goals.fetchCurrentGoal() == ReadingGoal(year: 2026, booksTarget: 12, booksCompleted: 2))
        #expect(try await goals.updateTarget(30) == ReadingGoal(year: 2026, booksTarget: 30, booksCompleted: 2))
        #expect(try await goals.updateTarget(0).booksTarget == 1)

        // A new year starts from last year's target and an empty count.
        let nextYear = LocalGoalsRepository(defaults: defaults, library: LocalLibraryRepository(seedItems: items),
                                            calendar: calendar, now: { date(2027, 1, 1) })
        #expect(try await nextYear.fetchCurrentGoal() == ReadingGoal(year: 2027, booksTarget: 1, booksCompleted: 0))
    }
}

extension GoalsTests {
    @Test func booksFinishedOnTheHomeLibraryCountOnce() async throws {
        let home = MockHomeLibrary(books: [TestBooks.make("a", title: "A"), TestBooks.make("b", title: "B"),
                                           TestBooks.make("c", title: "C")])
        try await home.setCompleted(serverID: "mock-0", true)
        try await home.setCompleted(serverID: "mock-1", true)
        let finishedHere = try await home.book(serverID: "mock-1").book
        let local = LocalLibraryRepository(seedItems: [
            LibraryItem(book: finishedHere, shelf: .finished, owned: true, finishedAt: Date()),
            LibraryItem(book: TestBooks.make("d", title: "D"), shelf: .finished, owned: true, finishedAt: Date())
        ])
        let goals = LocalGoalsRepository(defaults: defaults(), library: local)
        #expect(try await goals.fetchCurrentGoal().booksCompleted == 2)
        goals.homeLibrary = home
        // mock-0 and mock-1 from the server, d from the device; mock-1 is on both and counts once.
        #expect(try await goals.fetchCurrentGoal().booksCompleted == 3)

        await home.simulateFailure(.unreachable)
        #expect(try await goals.fetchCurrentGoal().booksCompleted == 2) // Away from home: the device's count.
    }
}

@MainActor
struct RecommendationsTests {
    @Test func seedsComeFromFavouritesThenWhatIsBeingRead() {
        let tolkien = Author(id: "/authors/OL26320A", name: "J.R.R. Tolkien")
        let preferences = UserPreferenceProfile(
            favoriteGenres: [Genre(id: "genre_scifi", name: "Science Fiction")],
            favoriteAuthors: [tolkien],
            dislikedGenres: [],
            readingPace: .moderate
        )
        let library = [
            LibraryItem(book: TestBooks.make("r1", title: "The Hobbit", author: tolkien), shelf: .reading, owned: true),
            LibraryItem(book: TestBooks.make("r2", title: "Dune", author: Author(id: "x", name: "Frank Herbert")), shelf: .reading, owned: true),
            LibraryItem(book: TestBooks.make("r3", title: "Disliked", author: Author(id: "y", name: "Someone")), shelf: .finished, owned: true, personalRating: 2),
            LibraryItem(book: TestBooks.make("r4", title: "Later", author: Author(id: "z", name: "Other")), shelf: .wantToRead, owned: false)
        ]
        let sources = OpenLibraryRecommendationsRepository.sources(preferences: preferences, library: library)
        #expect(sources.map(\.reason) == ["More from J.R.R. Tolkien", "Popular in Science Fiction", "Because you read Dune"])
        #expect(sources.map(\.query.searchQuery) == ["author_key:OL26320A", #"subject:"science fiction""#, #"author:"Frank Herbert""#])

        let fallback = OpenLibraryRecommendationsRepository.sources(preferences: .empty, library: [])
        #expect(fallback.map(\.reason) == ["Highly rated"])
    }

    @Test func excludesOwnedAndDislikedBooksAndCapsEachSeed() async throws {
        let genre = Genre(id: "genre_fantasy", name: "Fantasy")
        let horror = Genre(id: "genre_horror", name: "Horror")
        let owned = TestBooks.make("/works/OL1W", title: "Owned")
        let serverCopy = TestBooks.make("server:abc", title: "Same Book", author: Author(id: "s", name: "Writer"))
        var fantasy = (1...8).map { TestBooks.make("/works/OL\($0)0W", title: "Fantasy \($0)") }
        fantasy.insert(owned, at: 0)
        fantasy.append(TestBooks.make("/works/OL99W", title: "Same book!", author: Author(id: "/authors/OL9A", name: "writer")))
        fantasy.append(TestBooks.make("/works/OL98W", title: "Scary", genres: [Genre(id: "g", name: "Horror fiction")]))
        fantasy.append(TestBooks.make("/works/OL97W", title: "No cover", coverURL: nil))
        let discovery = FakeDiscovery(results: [
            #"subject:"fantasy""#: fantasy,
            "author:\"Writer\"": [TestBooks.make("/works/OL20W", title: "Fantasy 2"), TestBooks.make("/works/OL500W", title: "By writer")]
        ])
        let profile = MockProfileRepository()
        try await profile.updatePreferences(UserPreferenceProfile(favoriteGenres: [genre], favoriteAuthors: [], dislikedGenres: [horror], readingPace: .moderate))
        let library = LocalLibraryRepository(seedItems: [
            LibraryItem(book: owned, shelf: .finished, owned: true),
            LibraryItem(book: serverCopy, shelf: .reading, owned: true)
        ])
        let repository = OpenLibraryRecommendationsRepository(discovery: discovery, profile: profile, library: library, maximumResults: 6)
        let picks = try await repository.fetchRecommendations()

        #expect(picks.count == 6)
        let ids = picks.map(\.book.id)
        #expect(!ids.contains("/works/OL1W"))
        #expect(!ids.contains("/works/OL99W"))
        #expect(!ids.contains("/works/OL98W"))
        #expect(!ids.contains("/works/OL97W"))
        // Found by both seeds, so it ranks first and keeps the stronger seed's reason.
        #expect(picks.first?.book.id == "/works/OL20W")
        #expect(picks.first?.reason == "Popular in Fantasy")
        #expect(ids.contains("/works/OL500W"))
        #expect(picks.allSatisfy { $0.score > 0 && $0.score <= 1 })
        // The unrated finished book counts as enjoyed; its author's search fails and is skipped.
        // The searches run concurrently, so only which ones ran is fixed, not their order.
        #expect(Set(discovery.queries) == [#"subject:"fantasy""#, "author_key:OL0A", "author:\"Writer\""])
    }

    @Test func failedSeedsAreSkippedUnlessAllFail() async throws {
        let library = LocalLibraryRepository(seedItems: [
            LibraryItem(book: TestBooks.make("a", title: "A", author: Author(id: "1", name: "One")), shelf: .reading, owned: true),
            LibraryItem(book: TestBooks.make("b", title: "B", author: Author(id: "2", name: "Two")), shelf: .reading, owned: true)
        ])
        let profile = MockProfileRepository()
        try await profile.updatePreferences(.empty)
        let partial = FakeDiscovery(results: ["author:\"Two\"": [TestBooks.make("/works/OL5W", title: "Five")]])
        let picks = try await OpenLibraryRecommendationsRepository(discovery: partial, profile: profile, library: library)
            .fetchRecommendations()
        #expect(picks.map(\.reason) == ["Because you read B"])

        let failing = FakeDiscovery(results: [:])
        await #expect(throws: OpenLibraryRepositoryError.self) {
            _ = try await OpenLibraryRecommendationsRepository(discovery: failing, profile: profile, library: library)
                .fetchRecommendations()
        }
    }

    @Test func homeFeedKeepsSeedPicksUntilARefreshReturnsSomething() async {
        let feed = HomeFeedStore()
        let seed = feed.recommendations
        await feed.refreshRecommendations(from: StaticRecommendations(items: []))
        #expect(feed.recommendations == seed)
        #expect(!feed.hasLiveRecommendations)

        let fresh = [RecommendationItem(book: TestBooks.make("/works/OL7W", title: "Seven"), reason: "Highly rated", score: 0.8)]
        await feed.refreshRecommendations(from: StaticRecommendations(items: fresh))
        #expect(feed.recommendations == fresh)
        #expect(feed.hasLiveRecommendations)
    }

    @Test func homeFeedKeepsLivePicksForTheNextLaunch() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BookflowTests-\(UUID().uuidString)/recommendations.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let fresh = [RecommendationItem(book: TestBooks.make("/works/OL8W", title: "Eight"), reason: "Highly rated", score: 0.7)]
        let feed = HomeFeedStore(storageURL: url)
        #expect(!feed.hasLiveRecommendations)
        await feed.refreshRecommendations(from: StaticRecommendations(items: fresh))

        // The file is written in the background.
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: url.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let relaunched = HomeFeedStore(storageURL: url)
        #expect(relaunched.recommendations == fresh)
        #expect(relaunched.hasLiveRecommendations)
    }
}

enum TestBooks {
    static func make(_ id: String, title: String, author: Author = Author(id: "/authors/OL0A", name: "Author"),
                     genres: [Genre] = [], coverURL: URL? = URL(string: "https://covers.example/1.jpg")) -> Book {
        Book(id: id, title: title, subtitle: nil, authors: [author], genres: genres, description: nil,
             coverURL: coverURL, pageCount: 300, publicationYear: 2000, isbn10: nil, isbn13: nil)
    }
}

@MainActor
private final class FakeDiscovery: BookDiscovery {
    let results: [String: [Book]]
    private(set) var queries: [String] = []

    init(results: [String: [Book]]) { self.results = results }

    func discover(_ query: DiscoveryQuery, limit: Int) async throws -> [Book] {
        queries.append(query.searchQuery)
        guard let books = results[query.searchQuery] else { throw OpenLibraryRepositoryError.httpStatus(503) }
        return Array(books.prefix(limit))
    }
}

@MainActor
private final class StaticRecommendations: RecommendationsRepository {
    let items: [RecommendationItem]
    init(items: [RecommendationItem]) { self.items = items }
    func fetchRecommendations() async throws -> [RecommendationItem] { items }
}
