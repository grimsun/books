import Foundation

/// Composition root: wires the repositories and shared stores the screens read from.
@MainActor
final class AppEnvironment {
    let authRepository: any AuthRepository
    let booksRepository: any BooksRepository
    let library: LibraryStore
    let recommendationsRepository: any RecommendationsRepository
    let profileRepository: any ProfileRepository
    let goalsRepository: any GoalsRepository
    let session: SessionStore
    let homeFeed: HomeFeedStore

    init(
        authRepository: any AuthRepository,
        booksRepository: any BooksRepository,
        libraryRepository: any LibraryRepository,
        recommendationsRepository: any RecommendationsRepository,
        profileRepository: any ProfileRepository,
        goalsRepository: any GoalsRepository,
        session: SessionStore? = nil,
        homeFeed: HomeFeedStore? = nil
    ) {
        self.homeFeed = homeFeed ?? HomeFeedStore()
        self.authRepository = authRepository
        self.booksRepository = booksRepository
        library = LibraryStore(repository: libraryRepository)
        self.recommendationsRepository = recommendationsRepository
        self.profileRepository = profileRepository
        self.goalsRepository = goalsRepository
        self.session = session ?? SessionStore()
    }

    static func mock() -> AppEnvironment {
        AppEnvironment(
            authRepository: MockAuthRepository(),
            booksRepository: MockBooksRepository(),
            libraryRepository: MockLibraryRepository(),
            recommendationsRepository: MockRecommendationsRepository(),
            profileRepository: MockProfileRepository(),
            goalsRepository: MockGoalsRepository()
        )
    }

    static func app() -> AppEnvironment {
        #if DEBUG
        if ProcessInfo.processInfo.environment["BOOKFLOW_UI_TESTING"] == "1" { return uiTesting() }
        #endif
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bookflow")
        return local(books: OpenLibraryBooksRepository(), storageURL: folder.appendingPathComponent("library.json"),
                     seedItems: MockSeedData.libraryItems, defaults: .standard,
                     homeFeed: HomeFeedStore(storageURL: folder.appendingPathComponent("recommendations.json")))
    }

    /// Device-backed library, profile and session around the given book source.
    private static func local(books: any BooksRepository, storageURL: URL, seedItems: [LibraryItem],
                              defaults: UserDefaults, homeFeed: HomeFeedStore? = nil) -> AppEnvironment {
        let library = LocalLibraryRepository(storageURL: storageURL, seedItems: seedItems)
        let profile = LocalProfileRepository(defaults: defaults)
        let recommendations: any RecommendationsRepository = (books as? any BookDiscovery).map {
            OpenLibraryRecommendationsRepository(discovery: $0, profile: profile, library: library)
        } ?? MockRecommendationsRepository()
        return AppEnvironment(
            authRepository: MockAuthRepository(),
            booksRepository: books,
            libraryRepository: library,
            recommendationsRepository: recommendations,
            profileRepository: profile,
            goalsRepository: LocalGoalsRepository(defaults: defaults, library: library),
            session: SessionStore(defaults: defaults),
            homeFeed: homeFeed
        )
    }

    #if DEBUG
    /// Isolated storage and deterministic fixtures for UI tests.
    private static func uiTesting() -> AppEnvironment {
        let environment = ProcessInfo.processInfo.environment
        let defaults = UserDefaults(suiteName: "Bookflow.UITests")!
        let storageURL = FileManager.default.temporaryDirectory.appendingPathComponent("BookflowUITests/library.json")
        if environment["BOOKFLOW_RESET_TEST_DATA"] == "1" {
            defaults.removePersistentDomain(forName: "Bookflow.UITests")
            try? FileManager.default.removeItem(at: storageURL)
        }
        let seedItems = environment["BOOKFLOW_LARGE_LIBRARY"] == "1" ? largeLibrary(count: 1_000) : MockSeedData.libraryItems
        return local(books: MockBooksRepository(), storageURL: storageURL, seedItems: seedItems, defaults: defaults)
    }

    private static func largeLibrary(count: Int) -> [LibraryItem] {
        (0..<count).map { index in
            let sample = MockSeedData.books[index % MockSeedData.books.count]
            let book = Book(id: "stress-\(index)", title: sample.title, subtitle: sample.subtitle,
                            authors: sample.authors, genres: sample.genres, description: sample.description,
                            coverURL: sample.coverURL, pageCount: sample.pageCount,
                            publicationYear: sample.publicationYear, isbn10: sample.isbn10, isbn13: sample.isbn13)
            return LibraryItem(book: book, shelf: index.isMultiple(of: 2) ? .reading : .wantToRead, owned: false)
        }
    }
    #endif
}
