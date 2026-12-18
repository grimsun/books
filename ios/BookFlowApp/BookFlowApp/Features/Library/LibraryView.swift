import SwiftUI

struct LibraryView: View {
    let environment: AppEnvironment

    @State private var selectedShelf: Shelf?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(environment: AppEnvironment, initialShelf: Shelf? = nil) {
        self.environment = environment
        _selectedShelf = State(initialValue: initialShelf)
    }

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                LibraryGrid(environment: environment, selectedShelf: $selectedShelf)
            } else {
                list
            }
        }
        .bookflowPageBackground()
        .accessibilityIdentifier("library-scroll")
        .accessibilityValue(selectedShelf?.rawValue ?? "all")
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .large : .inline)
        .task {
            await environment.library.load()
        }
    }

    private var list: some View {
        let library = environment.library
        let visibleItems = library.items(on: selectedShelf)
        return List {
            ServerBooksSection(layout: .rail)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 18, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            DeviceBooksSection(layout: .rail)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 18, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            ShelfChips(selectedShelf: $selectedShelf)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 18, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Group {
                if let placeholder = LibraryPlaceholder(library: library, shelf: selectedShelf, isEmpty: visibleItems.isEmpty) {
                    placeholder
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
    }
}

/// Covers in an adaptive grid, for the wide iPad layout.
private struct LibraryGrid: View {
    let environment: AppEnvironment
    @Binding var selectedShelf: Shelf?

    var body: some View {
        let library = environment.library
        let visibleItems = library.items(on: selectedShelf)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ServerBooksSection(layout: .grid)

                DeviceBooksSection(layout: .grid)

                Text("Tracked books")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .padding(.top, 12)

                ShelfChips(selectedShelf: $selectedShelf)

                if let placeholder = LibraryPlaceholder(library: library, shelf: selectedShelf, isEmpty: visibleItems.isEmpty) {
                    placeholder
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 24, alignment: .top)],
                              alignment: .leading, spacing: 28) {
                        ForEach(visibleItems) { item in
                            NavigationLink {
                                BookDetailView(environment: environment, bookID: item.book.id, recommendationReason: nil, initialBook: item.book)
                            } label: {
                                LibraryGridTile(item: item)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.lift)
                            .accessibilityIdentifier("library-book-\(item.book.id)")
                        }
                    }
                }
            }
            .padding(.horizontal, BookflowLayout.pageMargin(.regular))
            .padding(.vertical, 16)
        }
    }
}

private struct LibraryGridTile: View {
    let item: LibraryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverImageContent(url: item.book.coverURL, pixels: 480)
                .equatable()
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .coverTileShadow()

            VStack(alignment: .leading, spacing: 3) {
                Text(item.book.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(2)
                Text(item.book.authorLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)

            // Same facts as the iPhone card: the shelf always, and progress when there is some.
            Text(item.shelf.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.bookflowGreen)
            if let progress = item.progress {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = progress.fraction(pageCount: item.book.pageCount) {
                        ProgressView(value: fraction)
                            .tint(Color.bookflowGreen)
                    }
                    Text(progress.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct ShelfChips: View {
    @Binding var selectedShelf: Shelf?

    var body: some View {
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
    }
}

/// Loading, error and empty states shared by the list and the grid.
private struct LibraryPlaceholder: View {
    let library: LibraryStore
    let shelf: Shelf?

    init?(library: LibraryStore, shelf: Shelf?, isEmpty: Bool) {
        guard library.isLoading || library.loadError != nil || isEmpty else { return nil }
        self.library = library
        self.shelf = shelf
    }

    var body: some View {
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
        } else {
            ContentUnavailableView(
                shelf == nil ? "No Books Yet" : "No \(shelf?.title ?? "Books") Yet",
                systemImage: "books.vertical",
                description: Text(shelf == nil ? "Saved books will show up here." : "Books on this shelf will show up here.")
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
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
