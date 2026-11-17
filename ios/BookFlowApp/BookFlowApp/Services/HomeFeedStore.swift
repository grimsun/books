import Foundation
import Observation

@Observable
@MainActor
final class HomeFeedStore {
    // The current discovery feed is curated sample data and can render immediately.
    var recommendations = MockSeedData.recommendations
    var selectedMoodID = MockSeedData.moodShelves.first?.id ?? ""
    var selectedReadingBookID: String?

    /// Shows the seed shelf until the library finishes its first load, keeping the first Home frame populated.
    func currentlyReading(in library: LibraryStore) -> [LibraryItem] {
        library.hasLoaded ? library.items(on: .reading) : Self.placeholderReading
    }

    private static let placeholderReading = MockSeedData.libraryItems.filter { $0.shelf == .reading }
}
