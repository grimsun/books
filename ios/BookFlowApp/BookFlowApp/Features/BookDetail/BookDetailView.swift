import SwiftUI

struct BookDetailView: View {
    let environment: AppEnvironment
    let bookID: String
    let recommendationReason: String?

    @State private var book: Book?
    @State private var selectedShelf: Shelf = .wantToRead
    @State private var progressValue = ""
    @State private var progressUnit: ProgressUnit = .page
    @State private var isSaving = false
    @State private var owned = false
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var statusMessage: String?
    @State private var retryCount = 0

    init(environment: AppEnvironment, bookID: String, recommendationReason: String?, initialBook: Book? = nil) {
        self.environment = environment
        self.bookID = bookID
        self.recommendationReason = recommendationReason
        _book = State(initialValue: initialBook ?? MockSeedData.booksByID[bookID])
    }

    private var isSaved: Bool { environment.library.item(id: bookID) != nil }

    var body: some View {
        ScrollView {
            if let book {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 16) {
                        RemoteCoverView(url: book.coverURL, width: 112, height: 168)

                        VStack(alignment: .leading, spacing: 8) {
                            Text(book.title)
                                .font(.title2.bold())
                            Text(book.authorLine)
                                .foregroundStyle(.secondary)
                            Text(book.genres.map(\.name).joined(separator: " • "))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let recommendationReason {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Why this")
                                .font(.headline)
                            Text(recommendationReason)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Shelf")
                            .font(.headline)
                        Picker("Shelf", selection: $selectedShelf) {
                            ForEach(Shelf.allCases) { shelf in
                                Text(shelf.title).tag(shelf)
                            }
                        }
                        .pickerStyle(.menu)

                        Button(isSaving ? "Saving..." : "Save to Library") {
                            Task { await saveBook(book) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Progress")
                            .font(.headline)
                        Picker("Progress unit", selection: $progressUnit) {
                            Text("Pages").tag(ProgressUnit.page)
                            Text("Percent").tag(ProgressUnit.percent)
                        }
                        .pickerStyle(.segmented)

                        TextField(progressUnit == .page ? "Current page" : "Percent complete", text: $progressValue)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("readingProgress")
                        Button("Update Progress") {
                            Task { await updateProgress(book) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!isSaved || isSaving || Int(progressValue) == nil)

                        if !isSaved {
                            Text("Save to your library to track progress.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("bookSaveStatus")
                    }

                    if let description = book.description {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("About")
                                .font(.headline)
                            Text(description)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
            } else if loadError == nil {
                ProgressView("Loading book...")
                    .padding(.top, 56)
            } else {
                ContentUnavailableView {
                    Label("Couldn't Load Book", systemImage: "book.closed")
                } description: {
                    Text(loadError ?? "Please try again.")
                } actions: {
                    Button("Try Again") { retryCount += 1 }
                }
            }
        }
        .navigationTitle("Book")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retryCount) { await loadBook() }
        .alert("Couldn't Save", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "Please try again.")
        }
    }

    @MainActor
    private func loadBook() async {
        loadError = nil
        await environment.library.load()
        if let saved = environment.library.item(id: bookID) {
            book = saved.book
            selectedShelf = saved.shelf
            owned = saved.owned
            progressUnit = saved.progress?.progressUnit ?? .page
            progressValue = saved.progress.map { String($0.progressValue) } ?? ""
            return
        }
        do {
            book = try await environment.booksRepository.fetchBook(id: bookID)
        } catch {
            // A failed metadata refresh keeps the book that opened this screen.
            if !Task.isCancelled, book == nil { loadError = error.localizedDescription }
        }
    }

    @MainActor
    private func saveBook(_ book: Book) async {
        isSaving = true
        statusMessage = nil
        defer { isSaving = false }
        do {
            try await environment.library.save(book, shelf: selectedShelf, owned: owned)
            statusMessage = "Saved to \(selectedShelf.title)"
        } catch {
            saveError = error.localizedDescription
        }
    }

    @MainActor
    private func updateProgress(_ book: Book) async {
        guard let value = Int(progressValue) else { return }
        isSaving = true
        statusMessage = nil
        defer { isSaving = false }
        do {
            let progress = ReadingProgress(progressUnit: progressUnit, progressValue: value)
            try await environment.library.updateProgress(bookID: book.id, progress: progress)
            statusMessage = "Progress updated"
        } catch {
            saveError = error.localizedDescription
        }
    }
}
