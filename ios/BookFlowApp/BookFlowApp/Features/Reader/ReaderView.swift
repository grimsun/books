import Observation
import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit

/// What the reader needs to open a book, wherever it came from (a device file or the home server).
struct ReaderDocument: Identifiable {
    let id: String
    let title: String
    let format: ReadableBook.Format
    let fileURL: URL
    /// Readium Locator JSON to start from.
    let initialLocatorJSON: String?
    /// 0...1 to start from when there's no locator, e.g. a position synced from KOReader or Readest.
    var initialProgression: Double? = nil
    /// Called with the Locator JSON and total progression, debounced while reading and on close.
    let savePosition: @MainActor (String, Double?) -> Void
    var onOpen: @MainActor () -> Void = {}

    /// A book stored on the device.
    static func device(_ book: ReadableBook, library: ReaderLibrary) -> ReaderDocument {
        ReaderDocument(id: book.id, title: book.title, format: book.format, fileURL: library.fileURL(for: book),
                       initialLocatorJSON: book.locatorJSON,
                       initialProgression: nil,
                       savePosition: { json, progression in
                           library.savePosition(bookID: book.id, locatorJSON: json, totalProgression: progression)
                       },
                       onOpen: { library.markOpened(bookID: book.id) })
    }
}

/// Full-screen reader for one book: Readium's EPUB or PDF navigator under a chrome that fades away.
struct ReaderView: View {
    let document: ReaderDocument
    let settings: ReaderSettings

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var model: ReaderModel?
    @State private var showContents = false
    @State private var showSettings = false
    @State private var loadError: String?

    var body: some View {
        ZStack {
            settings.appearance.background.ignoresSafeArea()

            if let model {
                ReaderNavigatorRepresentable(model: model)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("reader-content")

                ReaderChrome(model: model, settings: settings,
                             onClose: close,
                             onContents: { showContents = true },
                             onSettings: { showSettings = true })
                    .opacity(model.chromeVisible ? 1 : 0)
                    .allowsHitTesting(model.chromeVisible)
                    .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn't Open Book", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Close") { dismiss() }
                }
            } else {
                ProgressView()
                    .accessibilityIdentifier("reader-loading")
            }
        }
        .preferredColorScheme(settings.appearance.colorScheme)
        .statusBarHidden(!(model?.chromeVisible ?? true))
        .persistentSystemOverlays(model?.chromeVisible ?? true ? .automatic : .hidden)
        .task { await open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model?.saveNow() }
        }
        .onChange(of: settings.epubPreferences) { _, _ in model?.applySettings() }
        .onChange(of: settings.pdfPreferences) { _, _ in model?.applySettings() }
        // A sheet takes the keyboard; give it back so arrow keys keep turning pages afterwards.
        .sheet(isPresented: $showContents, onDismiss: { model?.focusNavigator() }) {
            if let model {
                ReaderContentsView(model: model)
                    .preferredColorScheme(settings.appearance.colorScheme)
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: { model?.focusNavigator() }) {
            ReaderSettingsView(settings: settings, format: document.format)
                .preferredColorScheme(settings.appearance.colorScheme)
                // Half height on iPhone; on iPad a form sheet that fits every option.
                .presentationDetents(horizontalSizeClass == .regular ? [.large] : [.medium, .large])
                .presentationSizing(.form)
        }
        // Keyboard shortcuts on the iPad keyboard.
        .background {
            Group {
                Button("Close Book", action: close).keyboardShortcut(.escape, modifiers: [])
                Button("Contents") { showContents = true }.keyboardShortcut("t", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func open() async {
        guard model == nil else { return }
        do {
            model = try await ReaderModel.open(document: document, settings: settings)
            document.onOpen()
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func close() {
        model?.saveNow()
        model?.close()
        dismiss()
    }
}

// MARK: - Model

@Observable
@MainActor
final class ReaderModel {
    let book: ReaderDocument
    let publication: Publication
    @ObservationIgnored let navigator: any VisualNavigator & UIViewController
    @ObservationIgnored private let settings: ReaderSettings
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingLocator: Locator?
    @ObservationIgnored private let delegate = NavigatorEvents()
    @ObservationIgnored private let directionalAdapter: DirectionalNavigationAdapter

    private(set) var locator: Locator?
    private(set) var contents: [ContentsEntry] = []
    private(set) var positionCount: Int?
    var chromeVisible = true

    struct ContentsEntry: Identifiable {
        let id: Int
        let link: ReadiumShared.Link
        let title: String
        let depth: Int
    }

    static func open(document: ReaderDocument, settings: ReaderSettings) async throws -> ReaderModel {
        let publication = try await ReadiumOpener.shared.open(document.fileURL)
        var initial = document.initialLocatorJSON.flatMap { try? Locator(jsonString: $0) }
        if initial == nil, let fraction = document.initialProgression, fraction > 0 {
            initial = await publication.locate(progression: min(fraction, 1))
        }
        let navigator: any VisualNavigator & UIViewController
        if publication.conforms(to: .pdf) {
            navigator = try PDFNavigatorViewController(
                publication: publication, initialLocation: initial,
                config: .init(preferences: settings.pdfPreferences))
        } else if publication.conforms(to: .epub) {
            navigator = try EPUBNavigatorViewController(
                publication: publication, initialLocation: initial,
                config: .init(preferences: settings.epubPreferences))
        } else {
            throw ReadiumOpener.OpenError.open("Only EPUB and PDF are supported.")
        }
        let model = ReaderModel(book: document, publication: publication, navigator: navigator, settings: settings)
        await model.loadContents()
        return model
    }

    private init(book: ReaderDocument, publication: Publication, navigator: any VisualNavigator & UIViewController,
                 settings: ReaderSettings) {
        self.book = book
        self.publication = publication
        self.navigator = navigator
        self.settings = settings
        locator = navigator.currentLocation
        directionalAdapter = DirectionalNavigationAdapter(animatedTransition: true)

        delegate.onLocationChange = { [weak self] locator in self?.locationDidChange(locator) }
        if let epub = navigator as? EPUBNavigatorViewController {
            epub.delegate = delegate
        } else if let pdf = navigator as? PDFNavigatorViewController {
            pdf.delegate = delegate
        }

        // Edge taps, swipes and arrow/space keys turn pages; a tap elsewhere shows or hides the chrome.
        directionalAdapter.bind(to: navigator)
        _ = navigator.addObserver(.tap { [weak self] _ in
            self?.chromeVisible.toggle()
            return true
        })
    }

    var totalProgression: Double {
        locator?.locations.totalProgression ?? 0
    }

    var progressLabel: String {
        let percent = totalProgression.formatted(.percent.precision(.fractionLength(0)))
        if let position = locator?.locations.position, let positionCount, positionCount > 0 {
            let unit = book.format == .pdf ? "Page" : "Location"
            return "\(unit) \(position) of \(positionCount) · \(percent)"
        }
        return percent
    }

    var chapterTitle: String? {
        locator?.title
    }

    func go(to entry: ContentsEntry) async {
        _ = await navigator.go(to: entry.link)
        chromeVisible = false
    }

    func go(toProgression progression: Double) async {
        if let target = await publication.locate(progression: progression) {
            _ = await navigator.go(to: target)
        }
    }

    func applySettings() {
        if let epub = navigator as? EPUBNavigatorViewController {
            epub.submitPreferences(settings.epubPreferences)
        } else if let pdf = navigator as? PDFNavigatorViewController {
            pdf.submitPreferences(settings.pdfPreferences)
        }
    }

    /// Hardware keyboard page turns go to the first responder.
    func focusNavigator() {
        navigator.becomeFirstResponder()
    }

    /// Writes the position right away, e.g. when the book closes or the app goes to the background.
    func saveNow() {
        saveTask?.cancel()
        guard let locator = pendingLocator ?? locator else { return }
        pendingLocator = nil
        guard let json = try? locator.jsonString() else { return }
        book.savePosition(json, locator.locations.totalProgression)
    }

    func close() {
        publication.close()
    }

    private func locationDidChange(_ locator: Locator) {
        self.locator = locator
        pendingLocator = locator
        // Page turns come quickly; write at most every couple of seconds.
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func loadContents() async {
        var entries: [ContentsEntry] = []
        func walk(_ links: [ReadiumShared.Link], depth: Int) {
            for link in links {
                entries.append(ContentsEntry(id: entries.count, link: link,
                                             title: link.title ?? link.href, depth: depth))
                walk(link.children, depth: depth + 1)
            }
        }
        if case let .success(toc) = await publication.tableOfContents() {
            walk(toc, depth: 0)
        }
        if entries.isEmpty {
            walk(publication.readingOrder, depth: 0)
        }
        contents = entries
        if case let .success(positions) = await publication.positions() {
            positionCount = positions.count
        }
    }
}

/// Bridges Readium's delegate callbacks to the model.
@MainActor
private final class NavigatorEvents: EPUBNavigatorDelegate, PDFNavigatorDelegate {
    var onLocationChange: ((Locator) -> Void)?

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        onLocationChange?(locator)
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    /// Reflowable EPUB text starts below the title bar and ends above the progress scrubber, so the
    /// chrome never covers it. The window's safe area (notch, home indicator) comes on top of that.
    /// PDFs and fixed-layout EPUBs keep Readium's own insets.
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        guard let epub = navigator as? EPUBNavigatorViewController,
              epub.publication.metadata.layout != .fixed else { return nil }
        let safeArea = epub.view.window?.safeAreaInsets ?? .zero
        let compactHeight = epub.traitCollection.verticalSizeClass == .compact
        return UIEdgeInsets(top: safeArea.top + (compactHeight ? 52 : 64),
                            left: safeArea.left,
                            bottom: safeArea.bottom + (compactHeight ? 64 : 84),
                            right: safeArea.right)
    }
}

// MARK: - UIKit host

private struct ReaderNavigatorRepresentable: UIViewControllerRepresentable {
    let model: ReaderModel

    func makeUIViewController(context: Context) -> ReaderHostController {
        ReaderHostController(navigator: model.navigator)
    }

    func updateUIViewController(_ controller: ReaderHostController, context: Context) {}
}

/// Hosts the navigator so it gets a proper view controller parent (selection menus, responder chain, keys).
final class ReaderHostController: UIViewController {
    private let navigator: UIViewController

    init(navigator: UIViewController) {
        self.navigator = navigator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Hardware keyboard page turns go to the first responder.
        navigator.becomeFirstResponder()
    }
}

// MARK: - Chrome

private struct ReaderChrome: View {
    let model: ReaderModel
    let settings: ReaderSettings
    let onClose: () -> Void
    let onContents: () -> Void
    let onSettings: () -> Void

    @State private var scrubValue: Double?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Close book")
                .accessibilityIdentifier("reader-close")

                VStack(spacing: 2) {
                    Text(model.book.title)
                        .font(.headline)
                        .lineLimit(1)
                    if let chapter = model.chapterTitle, !chapter.isEmpty {
                        Text(chapter)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)

                Button(action: onContents) {
                    Image(systemName: "list.bullet")
                }
                .accessibilityLabel("Contents")
                .accessibilityIdentifier("reader-contents")

                Button(action: onSettings) {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Reading settings")
                .accessibilityIdentifier("reader-settings")
            }
            .font(.title3)
            .buttonStyle(.glass)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Spacer()

            VStack(spacing: 6) {
                Slider(value: Binding(
                    get: { scrubValue ?? model.totalProgression },
                    set: { scrubValue = $0 }
                ), in: 0...1) { editing in
                    if !editing, let target = scrubValue {
                        Task {
                            await model.go(toProgression: target)
                            scrubValue = nil
                        }
                    }
                }
                .accessibilityIdentifier("reader-progress")

                Text(scrubValue.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? model.progressLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("reader-progress-label")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .frame(maxWidth: 720)
        }
        .tint(Color.bookflowGreen)
        .foregroundStyle(settings.appearance.foreground)
    }
}

private struct ReaderContentsView: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(model.contents) { entry in
                Button {
                    dismiss()
                    Task { await model.go(to: entry) }
                } label: {
                    Text(entry.title)
                        .foregroundStyle(.primary)
                        .padding(.leading, CGFloat(entry.depth) * 16)
                        .fontWeight(isCurrent(entry) ? .semibold : .regular)
                }
                .listRowBackground(isCurrent(entry) ? Color.bookflowSage.opacity(0.5) : nil)
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func isCurrent(_ entry: ReaderModel.ContentsEntry) -> Bool {
        guard let href = model.locator?.href.string else { return false }
        return entry.link.href.split(separator: "#").first.map(String.init) == href
    }
}

private struct ReaderSettingsView: View {
    @Bindable var settings: ReaderSettings
    let format: ReadableBook.Format
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Theme") {
                    Picker("Theme", selection: $settings.appearance) {
                        ForEach(ReaderSettings.Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                if format == .epub {
                    Section("Text") {
                        Picker("Font", selection: $settings.typeface) {
                            ForEach(ReaderSettings.Typeface.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)

                        Stepper(value: $settings.fontSize, in: 0.6...2.5, step: 0.1) {
                            LabeledContent("Size", value: settings.fontSize.formatted(.percent.precision(.fractionLength(0))))
                        }
                        .accessibilityIdentifier("reader-font-size")

                        if settings.typeface != .original {
                            Stepper(value: $settings.lineHeight, in: 1.0...2.0, step: 0.1) {
                                LabeledContent("Line spacing", value: settings.lineHeight.formatted(.number.precision(.fractionLength(1))))
                            }
                        }

                        Stepper(value: $settings.pageMargins, in: 0.5...2.0, step: 0.25) {
                            LabeledContent("Margins", value: settings.pageMargins.formatted(.number.precision(.fractionLength(2))))
                        }
                    }
                }

                Section {
                    Toggle("Scroll instead of turning pages", isOn: $settings.scroll)
                    Toggle("Two pages in landscape", isOn: $settings.twoPagesInLandscape)
                        // Scrolled EPUB text is one continuous column; PDFs can still scroll two-up.
                        .disabled(format == .epub && settings.scroll)
                } header: {
                    Text("Layout")
                } footer: {
                    if format == .epub && settings.scroll {
                        Text("Two pages apply when turning pages.")
                    }
                }
            }
            .navigationTitle("Reading Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
