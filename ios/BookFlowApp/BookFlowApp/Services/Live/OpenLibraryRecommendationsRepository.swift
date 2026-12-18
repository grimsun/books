import Foundation

/// One Open Library discovery search: works on a subject, or by an author.
nonisolated struct DiscoveryQuery: Hashable, Sendable {
    nonisolated enum Kind: Hashable, Sendable {
        case subject(String)
        /// `key` is an Open Library author key such as `/authors/OL1A`; without one the name is searched.
        case author(key: String?, name: String)
    }

    let kind: Kind

    static func subject(_ name: String) -> DiscoveryQuery { DiscoveryQuery(kind: .subject(name)) }
    static func author(key: String?, name: String) -> DiscoveryQuery { DiscoveryQuery(kind: .author(key: key, name: name)) }

    /// The `q` parameter for Open Library's search.json.
    var searchQuery: String {
        switch kind {
        case .subject(let name):
            return "subject:\"\(Self.quoted(name.lowercased()))\""
        case .author(let key, let name):
            if let key, key.hasPrefix("/authors/") { return "author_key:\(key.dropFirst("/authors/".count))" }
            return "author:\"\(Self.quoted(name))\""
        }
    }

    private static func quoted(_ text: String) -> String { text.replacingOccurrences(of: "\"", with: " ") }
}

@MainActor
protocol BookDiscovery {
    func discover(_ query: DiscoveryQuery, limit: Int) async throws -> [Book]
}

/// Recommendations from Open Library, seeded by the reader's favourite genres and authors and by
/// what they are reading or have finished. Books already in the library and disliked genres are left out.
@MainActor
final class OpenLibraryRecommendationsRepository: RecommendationsRepository {
    struct Source: Equatable {
        let query: DiscoveryQuery
        let reason: String
        let weight: Double
    }

    private let discovery: any BookDiscovery
    private let profile: any ProfileRepository
    private let library: any LibraryRepository
    private let maximumResults: Int
    private let perSourceLimit = 15
    private let perSourceCap = 4

    init(discovery: any BookDiscovery, profile: any ProfileRepository, library: any LibraryRepository,
         maximumResults: Int = 12) {
        self.discovery = discovery
        self.profile = profile
        self.library = library
        self.maximumResults = maximumResults
    }

    func fetchRecommendations() async throws -> [RecommendationItem] {
        let preferences = (try? await profile.fetchPreferences()) ?? .empty
        let items = try await library.fetchLibrary(shelf: nil)
        let sources = Self.sources(preferences: preferences, library: items)

        // All searches at once; the discovery source spaces the requests themselves. Results are merged in
        // seed order, so the ranking doesn't depend on which response arrives first.
        let results = await withTaskGroup(of: (Int, Result<[Book], Error>).self) { group in
            for (sourceIndex, source) in sources.enumerated() {
                group.addTask { @MainActor [self] in
                    do {
                        return (sourceIndex, .success(try await discovery.discover(source.query, limit: perSourceLimit)))
                    } catch {
                        return (sourceIndex, .failure(error))
                    }
                }
            }
            var results = [Result<[Book], Error>?](repeating: nil, count: sources.count)
            for await (sourceIndex, result) in group { results[sourceIndex] = result }
            return results.compactMap { $0 }
        }
        try Task.checkCancellation()

        var candidates: [String: Candidate] = [:]
        var lastError: Error?
        var succeeded = false
        for (sourceIndex, (source, result)) in zip(sources, results).enumerated() {
            let books: [Book]
            switch result {
            case .success(let found):
                books = found
                succeeded = true
            case .failure(let error):
                lastError = error
                continue
            }
            for (rank, book) in books.enumerated() {
                let score = source.weight * (1 - 0.5 * Double(rank) / Double(perSourceLimit))
                if var existing = candidates[book.id] {
                    // Found by more than one seed: a stronger signal than either alone.
                    existing.score += 0.25 * score
                    candidates[book.id] = existing
                } else {
                    candidates[book.id] = Candidate(book: book, reason: source.reason, sourceIndex: sourceIndex, score: score)
                }
            }
        }
        if !succeeded, let lastError { throw lastError }

        let excluded = Exclusions(library: items, dislikedGenres: preferences.dislikedGenres)
        let ranked = candidates.values
            .filter { !excluded.contains($0.book) && $0.book.coverURL != nil }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.book.id < $1.book.id }
        return pick(from: ranked).map {
            RecommendationItem(book: $0.book, reason: $0.reason, score: min(1, ($0.score * 100).rounded() / 100))
        }
    }

    /// Takes the best candidates, at most `perSourceCap` from each seed so one genre can't fill the shelf,
    /// then tops up from the rest if there aren't enough.
    private func pick(from ranked: [Candidate]) -> [Candidate] {
        var picked: [Candidate] = []
        var perSource: [Int: Int] = [:]
        var overflow: [Candidate] = []
        for candidate in ranked {
            guard picked.count < maximumResults else { break }
            if perSource[candidate.sourceIndex, default: 0] < perSourceCap {
                picked.append(candidate)
                perSource[candidate.sourceIndex, default: 0] += 1
            } else {
                overflow.append(candidate)
            }
        }
        picked.append(contentsOf: overflow.prefix(maximumResults - picked.count))
        return picked
    }

    /// The searches to run, strongest signal first.
    static func sources(preferences: UserPreferenceProfile, library: [LibraryItem]) -> [Source] {
        var sources: [Source] = []
        var authorNames: Set<String> = []

        for author in preferences.favoriteAuthors.prefix(2) where authorNames.insert(normalized(author.name)).inserted {
            sources.append(Source(query: .author(key: author.id, name: author.name), reason: "More from \(author.name)", weight: 1.1))
        }
        for genre in preferences.favoriteGenres.prefix(3) {
            sources.append(Source(query: .subject(GenreCatalog.discoverySubject(for: genre)), reason: "Popular in \(genre.name)", weight: 1.0))
        }
        // Authors of what's being read or was enjoyed, most recently added first.
        let read = library.filter { $0.shelf == .reading || ($0.shelf == .finished && ($0.personalRating ?? 5) >= 4) }
        var added = 0
        for item in read where added < 2 {
            guard let author = item.book.authors.first, authorNames.insert(normalized(author.name)).inserted else { continue }
            sources.append(Source(query: .author(key: author.id, name: author.name),
                                  reason: "Because you read \(item.book.title)", weight: 1.0))
            added += 1
        }
        if sources.isEmpty {
            sources.append(Source(query: .subject("fiction"), reason: "Highly rated", weight: 0.8))
        }
        return sources
    }

    nonisolated static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private struct Candidate {
        let book: Book
        let reason: String
        let sourceIndex: Int
        var score: Double
    }

    /// Books the reader already has (by id, or by title and first author for copies from another source)
    /// and books tagged with a disliked genre.
    private struct Exclusions {
        let ids: Set<String>
        let titles: Set<String>
        let disliked: [String]

        init(library: [LibraryItem], dislikedGenres: [Genre]) {
            ids = Set(library.map(\.book.id))
            titles = Set(library.map { Self.titleKey($0.book) })
            disliked = dislikedGenres.map { OpenLibraryRecommendationsRepository.normalized($0.name) }.filter { !$0.isEmpty }
        }

        func contains(_ book: Book) -> Bool {
            if ids.contains(book.id) || titles.contains(Self.titleKey(book)) { return true }
            let genres = book.genres.map { OpenLibraryRecommendationsRepository.normalized($0.name) }
            return disliked.contains { dislike in genres.contains { $0.contains(dislike) } }
        }

        static func titleKey(_ book: Book) -> String {
            let title = OpenLibraryRecommendationsRepository.normalized(book.title)
            let author = book.authors.first.map { OpenLibraryRecommendationsRepository.normalized($0.name) } ?? ""
            return "\(title)|\(author)"
        }
    }
}
