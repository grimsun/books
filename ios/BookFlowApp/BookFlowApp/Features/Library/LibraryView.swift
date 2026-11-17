import SwiftUI

struct LibraryView: View {
    let environment: AppEnvironment

    @State private var selectedShelf: Shelf?

    init(environment: AppEnvironment, initialShelf: Shelf? = nil) {
        self.environment = environment
        _selectedShelf = State(initialValue: initialShelf)
    }

    var body: some View {
        let library = environment.library
        let visibleItems = library.items(on: selectedShelf)
        List {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    SelectableChip(title: "All books", isSelected: selectedShelf == nil) {
                        selectedShelf = nil
                    }
                    .accessibilityIdentifier("library-shelf-all")

                    ForEach(Shelf.allCases) { shelf in
                        SelectableChip(title: shelf.title, isSelected: selectedShelf == shelf) {
                            selectedShelf = shelf
                        }
                        .accessibilityIdentifier("library-shelf-\(shelf.rawValue)")
                    }
                }
                .padding(.horizontal, 1)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 18, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Group {
                if library.isLoading {
                    ProgressView("Loading library...")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                } else if let errorMessage = library.loadError {
                    ContentUnavailableView {
                        Label("Couldn't Load Library", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Try Again") { Task { await library.load() } }
                    }
                } else if visibleItems.isEmpty {
                    ContentUnavailableView(
                        selectedShelf == nil ? "No Books Yet" : "No \(selectedShelf?.title ?? "Books") Yet",
                        systemImage: "books.vertical",
                        description: Text(selectedShelf == nil ? "Saved books will show up here." : "Books on this shelf will show up here.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                } else {
                    ForEach(visibleItems) { item in
                        NavigationLink {
                            BookDetailView(environment: environment, bookID: item.book.id, recommendationReason: nil, initialBook: item.book)
                        } label: {
                            LibraryItemCard(item: item)
                        }
                        .buttonStyle(.plain)
                        .navigationLinkIndicatorVisibility(.hidden)
                        .accessibilityIdentifier("library-book-\(item.book.id)")
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 14, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .listRowSpacing(0)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.top, 12, for: .scrollContent)
        .contentMargins(.bottom, 14, for: .scrollContent)
        .bookflowPageBackground()
        .accessibilityIdentifier("library-scroll")
        .accessibilityValue(selectedShelf?.rawValue ?? "all")
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await environment.library.load()
        }
    }
}

private struct LibraryItemCard: View {
    let item: LibraryItem

    var body: some View {
        BookSummaryCard(book: item.book, coverWidth: 98, coverHeight: 144, textSpacing: 8) {
            HStack {
                Text(item.shelf.title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.bookflowGreen)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.bookflowSage.opacity(0.9))
                    .clipShape(Capsule())

                Spacer(minLength: 0)
            }
        } footer: {
            if let progress = item.progress {
                VStack(alignment: .leading, spacing: 6) {
                    Text(progress.label)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    if let fraction = progress.fraction(pageCount: item.book.pageCount) {
                        ProgressView(value: fraction)
                            .tint(Color.bookflowGreen)
                    }
                }
            }
        }
    }
}
