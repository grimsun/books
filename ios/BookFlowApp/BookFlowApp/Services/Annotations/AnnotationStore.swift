import Foundation

/// Highlights and notes on this device, saved at once and synced with the home library when it's reachable.
///
/// Every book's annotations live here, whether or not the book is on the server; only home-library books
/// (`"server:<id>"`) sync. Edits made offline wait in a queue. `sync(with:serverKey:)` sends the queue,
/// then pulls what other devices changed. The later `modified` wins; when the server's copy wins, it
/// replaces the local one.
actor AnnotationStore {
    nonisolated struct SyncReport: Equatable, Sendable {
        var pushed = 0
        var pulled = 0
        /// Local edits replaced by a later edit from another device.
        var overridden = 0
        /// True when another sync was already running and this call did nothing.
        var skipped = false
    }

    private nonisolated struct State: Codable {
        var annotations: [String: BookAnnotation] = [:]
        var pending: Set<String> = []
        /// The `since` for the next pull, per server.
        var serverTimes: [String: String] = [:]
    }

    private let storageURL: URL?
    private let now: @Sendable () -> Date
    private var state: State
    private var isSyncing = false

    /// `storageURL` nil keeps everything in memory (previews, tests).
    init(storageURL: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.storageURL = storageURL
        self.now = now
        if let storageURL, let data = try? Data(contentsOf: storageURL),
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            state = saved
        } else {
            state = State()
        }
    }

    /// The app's store in Application Support.
    static func onDevice() -> AnnotationStore {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bookflow/annotations.json")
        return AnnotationStore(storageURL: url)
    }

    // MARK: Reading and editing

    /// A book's live annotations in reading order.
    func annotations(bookID: String) -> [BookAnnotation] {
        state.annotations.values.filter { $0.bookID == bookID }.inReadingOrder
    }

    /// Every live annotation, most recently changed first, for a notebook view.
    func allAnnotations() -> [BookAnnotation] {
        state.annotations.values.filter { !$0.deleted }.sorted { $0.modified > $1.modified }
    }

    var hasPendingChanges: Bool { !state.pending.isEmpty }

    @discardableResult
    func add(bookID: String, locatorJSON: String, style: BookAnnotation.Style = .highlight,
             color: BookAnnotation.Color = .yellow, note: String? = nil) -> BookAnnotation {
        let annotation = BookAnnotation(bookID: bookID, locatorJSON: locatorJSON, style: style, color: color,
                                        note: Self.cleaned(note), created: now())
        record(annotation)
        return annotation
    }

    /// Changes style, colour or note. Returns nil when the annotation no longer exists.
    @discardableResult
    func update(id: String, style: BookAnnotation.Style? = nil, color: BookAnnotation.Color? = nil,
                note: String?? = nil) -> BookAnnotation? {
        guard var annotation = state.annotations[id], !annotation.deleted else { return nil }
        if let style { annotation.style = style }
        if let color { annotation.color = color }
        if let note { annotation.note = Self.cleaned(note) }
        annotation.modified = later(than: annotation.modified)
        record(annotation)
        return annotation
    }

    func delete(id: String) {
        guard var annotation = state.annotations[id], !annotation.deleted else { return }
        annotation.deleted = true
        annotation.locatorJSON = nil
        annotation.note = nil
        annotation.modified = later(than: annotation.modified)
        record(annotation)
    }

    // MARK: Sync

    /// Sends queued edits, then pulls changes from other devices. `serverKey` names the server (its URL),
    /// so switching servers starts a fresh pull. Throws when the server can't be reached or the session
    /// ended; whatever was synced before that is kept.
    @discardableResult
    func sync(with library: any HomeLibrary, serverKey: String) async throws -> SyncReport {
        guard !isSyncing else { return SyncReport(skipped: true) }
        isSyncing = true
        defer { isSyncing = false }
        var report = SyncReport()

        for id in state.pending.sorted() {
            guard let sent = state.annotations[id] else {
                state.pending.remove(id)
                continue
            }
            let result: AnnotationPushResult
            do {
                result = try await library.pushAnnotation(sent)
            } catch BooksServerError.notFound, BooksServerError.invalidLocator {
                // The book left the server, or the locator can't be sent: keep it on this device only.
                if state.annotations[id] == sent { state.pending.remove(id) }
                save()
                continue
            } catch {
                save()
                throw error
            }
            // The user may have edited it again while this was in flight; then the newer edit stays queued.
            guard state.annotations[id] == sent else { continue }
            switch result {
            case .saved:
                state.pending.remove(id)
                if sent.deleted { state.annotations[id] = nil }
                report.pushed += 1
            case .newerOnServer(let newer):
                state.pending.remove(id)
                state.annotations[id] = newer.deleted ? nil : newer
                report.overridden += 1
            }
            save()
        }

        let changes = try await library.annotationChanges(since: state.serverTimes[serverKey])
        for remote in changes.annotations {
            if let local = state.annotations[remote.id], state.pending.contains(remote.id), local.modified > remote.modified {
                continue // Ours is newer and goes out on the next sync.
            }
            if state.pending.remove(remote.id) != nil { report.overridden += 1 }
            state.annotations[remote.id] = remote.deleted ? nil : remote
            report.pulled += 1
        }
        state.serverTimes[serverKey] = changes.serverTime
        save()
        return report
    }

    // MARK: Plumbing

    private func record(_ annotation: BookAnnotation) {
        if annotation.deleted && annotation.serverBookID == nil {
            state.annotations[annotation.id] = nil
            state.pending.remove(annotation.id)
        } else {
            state.annotations[annotation.id] = annotation
            if annotation.serverBookID != nil { state.pending.insert(annotation.id) }
        }
        save()
    }

    /// Now, nudged past `date` so an edit always counts as newer than the one before it.
    private func later(than date: Date) -> Date {
        max(now(), date.addingTimeInterval(0.001))
    }

    private static func cleaned(_ note: String?) -> String? {
        guard let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func save() {
        guard let storageURL else { return }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: storageURL, options: .atomic)
        } catch {
            // A failed write keeps the edit in memory; the next change or sync retries the save.
        }
    }
}
