import Foundation
import Observation

@Observable
@MainActor
final class HomeFeedStore {
    /// The last live picks, kept from the previous launch, or curated sample data until the first
    /// `refreshRecommendations` succeeds, so Home renders immediately.
    var recommendations = MockSeedData.recommendations
    private(set) var hasLiveRecommendations = false
    private(set) var isRefreshingRecommendations = false
    var selectedMoodID = MockSeedData.moodShelves.first?.id ?? ""
    var selectedReadingBookID: String?

    @ObservationIgnored private let storageURL: URL?

    /// `storageURL` keeps the latest live picks between launches; nil keeps them in memory only.
    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        if let storageURL, let data = try? Data(contentsOf: storageURL),
           let saved = try? JSONDecoder().decode([RecommendationItem].self, from: data), !saved.isEmpty {
            recommendations = saved
            hasLiveRecommendations = true
        }
    }

    /// Shows the seed shelf until the library finishes its first load, keeping the first Home frame populated.
    func currentlyReading(in library: LibraryStore) -> [LibraryItem] {
        library.hasLoaded ? library.items(on: .reading) : Self.placeholderReading
    }

    /// Replaces the shelf with fresh picks. Failures and empty results keep what is shown.
    func refreshRecommendations(from repository: any RecommendationsRepository) async {
        guard !isRefreshingRecommendations else { return }
        isRefreshingRecommendations = true
        defer { isRefreshingRecommendations = false }
        guard let fresh = try? await repository.fetchRecommendations(), !fresh.isEmpty else { return }
        hasLiveRecommendations = true
        // Home asks again each time it appears; an unchanged shelf isn't replaced, so it doesn't redraw.
        guard fresh != recommendations else { return }
        recommendations = fresh
        save(fresh)
    }

    private func save(_ items: [RecommendationItem]) {
        guard let storageURL, let data = try? JSONEncoder().encode(items) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    private static let placeholderReading = MockSeedData.libraryItems.filter { $0.shelf == .reading }
}
