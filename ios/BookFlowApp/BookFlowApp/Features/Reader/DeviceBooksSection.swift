import SwiftUI
import UniformTypeIdentifiers

/// "On this iPad": books stored on the device that open in the reader, plus an Import button.
struct DeviceBooksSection: View {
    enum Layout { case grid, rail }

    let layout: Layout
    @Environment(ReaderLibrary.self) private var library
    @Environment(ReaderSettings.self) private var settings
    @State private var openBook: ReaderDocument?
    @State private var showImporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(UIDevice.current.userInterfaceIdiom == .pad ? "On this iPad" : "On this iPhone")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                Spacer()
                Button {
                    showImporter = true
                } label: {
                    Label("Import", systemImage: "plus")
                }
                .accessibilityIdentifier("reader-import")
            }

            if library.books.isEmpty {
                Text("Add EPUB or PDF files with Import, or drop them into Bookflow's folder in the Files app or Finder.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else if layout == .grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 24, alignment: .top)],
                          alignment: .leading, spacing: 28) {
                    tiles
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        tiles.frame(width: 120)
                    }
                    .padding(.horizontal, 1)
                }
            }

            if let error = library.importError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .task { await library.refresh() }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.epub, .pdf],
                      allowsMultipleSelection: true) { result in
            if case let .success(urls) = result {
                Task { await library.importFiles(urls) }
            }
        }
        .fullScreenCover(item: $openBook) { book in
            ReaderView(document: book, settings: settings)
        }
    }

    private var tiles: some View {
        ForEach(library.recentBooks) { book in
            Button {
                if let current = library.book(id: book.id) {
                    openBook = .device(current, library: library)
                }
            } label: {
                DeviceBookTile(book: book, coverURL: library.coverURL(for: book))
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .contextMenu {
                Button(role: .destructive) {
                    library.delete(book)
                } label: {
                    Label("Delete from Device", systemImage: "trash")
                }
            }
            .accessibilityIdentifier("device-book-\(book.id)")
        }
    }
}

private struct DeviceBookTile: View {
    let book: ReadableBook
    let coverURL: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LocalCover(url: coverURL, title: book.title)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .overlay(alignment: .topTrailing) {
                    Text(book.format.rawValue.uppercased())
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(6)
                }

            Text(book.title)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if !book.author.isEmpty {
                Text(book.author)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let progress = book.totalProgression, progress > 0 {
                ProgressView(value: progress)
                    .tint(Color.bookflowGreen)
            }
        }
        .contentShape(Rectangle())
    }
}

/// A cover image saved on disk, or a generated placeholder with the title.
private struct LocalCover: View {
    let url: URL
    let title: String
    @State private var image: UIImage?

    var body: some View {
        Color.clear.overlay {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color.bookflowGreen, Color.bookflowGreen.opacity(0.6)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(title)
                        .font(.system(.headline, design: .serif))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(12)
                }
            }
        }
        .task(id: url) {
            let url = url
            image = await Task.detached { UIImage(contentsOfFile: url.path)?.preparingForDisplay() }.value
        }
    }
}
