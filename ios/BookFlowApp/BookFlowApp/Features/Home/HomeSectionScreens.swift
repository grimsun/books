import SwiftUI

struct RecommendationListView: View {
    let environment: AppEnvironment
    let title: String
    let subtitle: String
    let items: [RecommendationItem]

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }

            ForEach(items) { item in
                NavigationLink {
                    BookDetailView(environment: environment, bookID: item.book.id, recommendationReason: item.reason, initialBook: item.book)
                } label: {
                    ListBookRow(book: item.book)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PopularGridView: View {
    let environment: AppEnvironment
    let tiles: [PopularBookTile]

    private let columns = [
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(tiles) { tile in
                    NavigationLink {
                        BookDetailView(environment: environment, bookID: tile.bookID, recommendationReason: nil)
                    } label: {
                        PopularThumbnail(bookID: tile.bookID)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(MockSeedData.booksByID[tile.bookID]?.title ?? "Book")
                }
            }
            .padding(14)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Popular")
        .navigationBarTitleDisplayMode(.inline)
    }
}

