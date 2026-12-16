import Foundation
import Observation

@Observable
@MainActor
final class HomeFeedStore {
    /// Curated sample data until the first `refreshRecommendations` succeeds, so Home renders immediately.
    var recommendations = MockSeedData.recommendations
    private(set) var hasLiveRecommendations = false
    private(set) var isRefreshingRecommendations = false
    var selectedMoodID = MockSeedData.moodShelves.first?.id ?? ""
    var selectedReadingBookID: String?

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
        recommendations = fresh
        hasLiveRecommendations = true
    }

    private static let placeholderReading = MockSeedData.libraryItems.filter { $0.shelf == .reading }
}
