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
    @State private var loadedAttempt: Int?
    @FocusState private var isEditingProgress: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(environment: AppEnvironment, bookID: String, recommendationReason: String?, initialBook: Book? = nil) {
        self.environment = environment
        self.bookID = bookID
        self.recommendationReason = recommendationReason
        _book = State(initialValue: initialBook ?? MockSeedData.booksByID[bookID])
    }

    private var savedItem: LibraryItem? { environment.library.item(id: bookID) }
    private var isSaved: Bool { savedItem != nil }
    /// Like the shelf button, Update Progress only lights up when there is something new to save.
    private var progressIsUnchanged: Bool {
        guard let saved = savedItem?.progress, let value = Int(progressValue) else { return false }
        return saved.progressUnit == progressUnit && saved.progressValue == value
    }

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

                        Button(isSaving ? "Saving..." : isSaved ? "Update Shelf" : "Save to Library") {
                            Task { await saveBook(book) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving || savedItem?.shelf == selectedShelf)
                        .accessibilityIdentifier("saveToLibrary")
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Progress")
                            .font(.headline)
                        Picker("Progress unit", selection: $progressUnit) {
                            Text("Pages").tag(ProgressUnit.page)
                            Text("Percent").tag(ProgressUnit.percent)
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 10) {
                            TextField(progressUnit == .page ? "Current page" : "Percent complete", text: $progressValue)
                                .keyboardType(.numberPad)
                                .textFieldStyle(.roundedBorder)
                                .focused($isEditingProgress)
                                .accessibilityIdentifier("readingProgress")
                            Button("Update Progress") {
                                isEditingProgress = false
                                Task { await updateProgress(book) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(!isSaved || isSaving || Int(progressValue) == nil || progressIsUnchanged)
                        }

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
                .padding(BookflowLayout.pageMargin(horizontalSizeClass))
                .frame(maxWidth: BookflowLayout.readableWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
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
        .scrollDismissesKeyboard(.interactively)
        .bookflowPageBackground()
        .toolbar {
            // The number pad has no return key. A keyboard toolbar would cover the progress row,
            // so the way to close it lives in the navigation bar.
            if isEditingProgress {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { isEditingProgress = false }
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
        // .task reruns whenever the screen reappears (e.g. after a tab switch); keep unsaved edits.
        guard loadedAttempt != retryCount else { return }
        loadError = nil
        await environment.library.load()
        guard !Task.isCancelled else { return }
        if let saved = environment.library.item(id: bookID) {
            loadedAttempt = retryCount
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
            guard !Task.isCancelled else { return }
            // A failed metadata refresh keeps the book that opened this screen.
            if book == nil { loadError = error.localizedDescription }
        }
        loadedAttempt = retryCount
    }

    @MainActor
    private func saveBook(_ book: Book) async {
        isSaving = true
        statusMessage = nil
        defer { isSaving = false }
        do {
            let wasSaved = isSaved
            try await environment.library.save(book, shelf: selectedShelf, owned: owned)
            statusMessage = "\(wasSaved ? "Moved" : "Saved") to \(selectedShelf.title)"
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
