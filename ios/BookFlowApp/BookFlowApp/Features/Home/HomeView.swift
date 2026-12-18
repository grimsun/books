import SwiftUI
import UIKit

struct HomeView: View {
    let environment: AppEnvironment

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var now = Date()

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header

                    if environment.session.showWeeklyRhythm {
                        WeeklyRhythmStrip(session: environment.session, now: now)
                    }

                    CurrentlyReadingSection(environment: environment, items: environment.homeFeed.currentlyReading(in: environment.library))

                    // Never recommend what's already in the library: covers the placeholder picks shown before
                    // the live ones arrive, and a book saved from this shelf a moment ago.
                    let recommended = environment.homeFeed.recommendations.filter { environment.library.item(id: $0.book.id) == nil }
                    if !recommended.isEmpty {
                        RecommendedSection(environment: environment, items: recommended)
                    }

                    PopularSection(environment: environment, tiles: MockSeedData.popularTiles)

                    MoodSection(environment: environment, shelves: MockSeedData.moodShelves)

                    ListsSection(environment: environment, curatedLists: MockSeedData.curatedLists)
                }
                .padding(.horizontal, BookflowLayout.pageMargin(horizontalSizeClass))
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .accessibilityIdentifier("home-scroll")
        }
        .bookflowPageBackground()
        .overlay(alignment: .top) {
            TopBezelFade()
                .allowsHitTesting(false)
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await environment.library.load()
            // Open Library picks seeded by the profile and the library; the seed shelf stays on failure.
            await environment.homeFeed.refreshRecommendations(from: environment.recommendationsRepository)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            // Posted at midnight and on time zone changes, so "today" moves while the app stays open.
            now = Date()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                now = Date()
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bookflow")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.bookflowGreen)
                Text("\(now.formatted(.dateTime.weekday(.wide))) reading")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
            }

            Spacer()

            ZStack {
                Circle()
                    .fill(Color.bookflowSurface)
                    .frame(width: 42, height: 42)

                Image(systemName: "books.vertical.fill")
                    .foregroundStyle(Color.bookflowGreen)
            }
            .overlay(
                Circle()
                    .stroke(Color.bookflowSurfaceStroke, lineWidth: 1)
            )
        }
    }
}

private struct TopBezelFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient.bookflowPage
                .frame(height: 18)

            LinearGradient(
                colors: [.bookflowCream, .bookflowCream.opacity(0.94), .bookflowCream.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 54)
        }
        .ignoresSafeArea(edges: .top)
    }
}

private struct WeeklyRhythmStrip: View {
    let session: SessionStore
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            ForEach(session.readingDays(now: now)) { day in
                let isFuture = Calendar.current.startOfDay(for: day.date) > Calendar.current.startOfDay(for: now)

                VStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(circleFill(for: day))
                            .frame(width: 34, height: 34)

                        if day.isCompleted {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(day.isToday ? Color(uiColor: .systemBackground) : Color.bookflowGreen)
                        } else {
                            Text(day.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(day.isToday ? Color(uiColor: .systemBackground) : Color.secondary)
                        }
                    }
                    .overlay(
                        Circle()
                            .stroke(circleStroke(for: day), lineWidth: day.isToday ? 1.5 : 1)
                    )

                    // The circle already names the weekday; the date tells which week this is.
                    Text(day.date.formatted(.dateTime.day()))
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.4) {
                    guard !isFuture else { return }
                    session.toggleReading(on: day.date)
                    let generator = UIImpactFeedbackGenerator(style: .light)
                    generator.impactOccurred()
                }
                .disabled(isFuture)
                .opacity(isFuture ? 0.5 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.date.formatted(.dateTime.weekday(.wide).month().day()))
                .accessibilityValue(day.isCompleted ? "Reading completed" : "Not completed")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier(day.isToday ? "reading-today" : "reading-day-\(day.id)")
                .accessibilityAction {
                    guard !isFuture else { return }
                    session.toggleReading(on: day.date)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func circleFill(for day: ReadingDayStatus) -> Color {
        if day.isToday {
            return Color.bookflowGreen
        }
        if day.isCompleted {
            return Color.bookflowSage
        }
        return Color.bookflowSurface
    }

    private func circleStroke(for day: ReadingDayStatus) -> Color {
        if day.isToday {
            return Color.bookflowSurfaceStroke
        }
        return Color.bookflowSurfaceStroke
    }
}

private struct RecommendedSection: View {
    let environment: AppEnvironment
    let items: [RecommendationItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HomeSectionHeader(
                title: "Recommended for you",
                subtitle: "A few strong picks based on your recent reading."
            ) {
                RecommendationListView(
                    environment: environment,
                    title: "Recommended for you",
                    subtitle: "A few strong picks based on your recent reading.",
                    items: items
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(items) { item in
                        NavigationLink {
                            BookDetailView(environment: environment, bookID: item.book.id, recommendationReason: item.reason, initialBook: item.book)
                        } label: {
                            RecommendationCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }
}

private struct MoodSection: View {
    let environment: AppEnvironment
    let shelves: [MoodRecommendationShelf]

    private var selectedMoodID: String { environment.homeFeed.selectedMoodID }

    private var selectedShelf: MoodRecommendationShelf? {
        shelves.first(where: { $0.id == selectedMoodID }) ?? shelves.first
    }

    private var selectedBooks: [Book] { selectedShelf?.books ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionHeader(
                title: "Pick a mood",
                subtitle: "Recommendations that match how you want to read right now."
            ) {
                RecommendationListView(
                    environment: environment,
                    title: selectedShelf?.title ?? "Pick a mood",
                    subtitle: "Recommendations that match how you want to read right now.",
                    items: selectedBooks.map {
                        RecommendationItem(book: $0, reason: selectedShelf?.title ?? "Mood pick", score: 0.0)
                    }
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(shelves) { shelf in
                        SelectableChip(title: shelf.title, isSelected: selectedMoodID == shelf.id) {
                            environment.homeFeed.selectedMoodID = shelf.id
                        }
                        .accessibilityIdentifier("home-mood-\(shelf.id)")
                    }
                }
                .padding(.horizontal, 1)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(selectedBooks) { book in
                        NavigationLink {
                            BookDetailView(environment: environment, bookID: book.id, recommendationReason: selectedShelf?.title, initialBook: book)
                        } label: {
                            MoodBookCard(book: book, moodTitle: selectedShelf?.title ?? "For you")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home-mood-book-\(book.id)")
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }
}

private struct ListsSection: View {
    let environment: AppEnvironment
    let curatedLists: [CuratedBookList]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionHeader(
                title: "Lists",
                subtitle: "Curated shelves built from multiple covers."
            ) {
                ListsIndexView(environment: environment, curatedLists: curatedLists)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(curatedLists) { list in
                        NavigationLink {
                            ListDetailView(environment: environment, list: list)
                        } label: {
                            CuratedListCard(list: list)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }
}

private struct CurrentlyReadingSection: View {
    let environment: AppEnvironment
    let items: [LibraryItem]
    private var selectedBookID: String? { environment.homeFeed.selectedReadingBookID }
    @State private var visibleBookID: String?

    private var selectedIndex: Int {
        items.firstIndex(where: { $0.id == selectedBookID }) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                HomeSectionTitle(
                    title: "Currently reading",
                    subtitle: nil,
                    fontSize: 28
                )

                Spacer()

                HStack(spacing: 10) {
                    if items.count > 1 {
                        Text("\(selectedIndex + 1) / \(items.count)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    NavigationLink("See all") {
                        LibraryView(environment: environment, initialShelf: .reading)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.bookflowGreen)
                }
            }

            if items.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(items) { item in
                            NavigationLink {
                                BookDetailView(environment: environment, bookID: item.book.id, recommendationReason: nil, initialBook: item.book)
                            } label: {
                                FeaturedReadingCard(item: item)
                                    .containerRelativeFrame(.horizontal)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $visibleBookID)
                .onChange(of: visibleBookID) { _, id in
                    if let id { environment.homeFeed.selectedReadingBookID = id }
                }
                .onAppear {
                    if visibleBookID == nil { visibleBookID = selectedBookID ?? items.first?.id }
                }
                .accessibilityIdentifier("currently-reading-rail")
                .accessibilityValue(selectedBookID ?? items.first?.id ?? "")
                .frame(height: 236)
            } else if let item = items.first {
                NavigationLink {
                    BookDetailView(environment: environment, bookID: item.book.id, recommendationReason: nil, initialBook: item.book)
                } label: {
                    FeaturedReadingCard(item: item)
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: items, initial: true) { _, newItems in
            if !newItems.contains(where: { $0.id == selectedBookID }) {
                environment.homeFeed.selectedReadingBookID = newItems.first?.id
                visibleBookID = newItems.first?.id
            }
        }
    }
}

private struct PopularSection: View {
    let environment: AppEnvironment
    let tiles: [PopularBookTile]

    private let spacing: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionHeader(
                title: "Popular",
                subtitle: "What readers are saving right now."
            ) {
                PopularGridView(environment: environment, tiles: tiles)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 76), spacing: spacing)],
                alignment: .leading,
                spacing: spacing
            ) {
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
        }
    }
}

private struct ListsIndexView: View {
    let environment: AppEnvironment
    let curatedLists: [CuratedBookList]

    var body: some View {
        List(curatedLists) { list in
            NavigationLink {
                ListDetailView(environment: environment, list: list)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(list.title)
                        .font(.headline)
                    Text(list.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle("Lists")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct HomeSectionHeader<Destination: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        HStack(alignment: .top) {
            HomeSectionTitle(title: title, subtitle: subtitle, fontSize: 24)
            Spacer()
            NavigationLink("See all") {
                destination()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.bookflowGreen)
        }
    }
}

private struct HomeSectionTitle: View {
    let title: String
    let subtitle: String?
    let fontSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .accessibilityIdentifier(title == "Lists" ? "home-lists-anchor" : "home-section-\(title)")
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct CuratedListCard: View {
    let list: CuratedBookList

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CuratedListMosaic(books: list.books)

            VStack(alignment: .leading, spacing: 4) {
                Text(list.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(list.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: 252, alignment: .leading)
    }
}

private struct CuratedListMosaic: View {
    let books: [Book]

    var body: some View {
        HStack(spacing: 6) {
            if let leading = books[safe: 0] {
                RemoteCoverView(url: leading.coverURL, width: 148, height: 206)
            }

            VStack(spacing: 6) {
                mosaicTile(for: books[safe: 1], width: 74, height: 100)

                ZStack(alignment: .bottomTrailing) {
                    mosaicTile(for: books[safe: 2], width: 74, height: 100)
                    if books.count > 3 {
                        countBadge(extraCount: books.count - 3)
                            .padding(8)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.bookflowSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder
    private func mosaicTile(for book: Book?, width: CGFloat, height: CGFloat) -> some View {
        if let book {
            RemoteCoverView(url: book.coverURL, width: width, height: height)
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.bookflowSurface)
                .frame(width: width, height: height)
        }
    }

    private func countBadge(extraCount: Int) -> some View {
        Text("+\(extraCount)")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.72), in: Capsule())
    }
}

struct PopularThumbnail: View {
    let bookID: String

    var body: some View {
        CoverImageContent(url: MockSeedData.booksByID[bookID]?.coverURL, pixels: 640)
            .equatable()
            .aspectRatio(1 / 1.46, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct FeaturedReadingCard: View {
    let item: LibraryItem

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.book.title)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)

                Text(item.book.authorLine)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(1)

                InverseCardTag(tag: item.book.genres.first?.name ?? item.shelf.title)

                if let progress = item.progress {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(progress.label)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.92))

                        if let fraction = progress.fraction(pageCount: item.book.pageCount) {
                            ProgressView(value: fraction)
                                .tint(Color(red: 0.84, green: 0.91, blue: 0.82))
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            RemoteCoverView(url: item.book.coverURL, width: 116, height: 168)
                .coverShadow(opacity: 0.12, radius: 16, y: 10)
                .rotationEffect(.degrees(2))
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.38, green: 0.48, blue: 0.37),
                            Color(red: 0.29, green: 0.37, blue: 0.28)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
    }
}

private struct RecommendationCard: View {
    let item: RecommendationItem

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            RemoteCoverView(url: item.book.coverURL, width: 136, height: 194)
            VStack(alignment: .leading, spacing: 7) {
                Text(item.book.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.book.authorLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                CardTagRow(tag: recommendationTag)
            }
        }
        .frame(width: 140, alignment: .leading)
    }

    private var recommendationTag: String {
        item.book.genres.first?.name ?? item.reasonTag ?? "Recommended"
    }
}

private struct MoodBookCard: View {
    let book: Book
    let moodTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            RemoteCoverView(url: book.coverURL, width: 136, height: 194)

            VStack(alignment: .leading, spacing: 7) {
                Text(book.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(book.authorLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                CardTagRow(tag: book.genres.first?.name ?? moodTitle)
            }
        }
        .frame(width: 140, alignment: .leading)
    }
}

private struct CardTagRow: View {
    let tag: String

    var body: some View {
        Text(tag)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.bookflowSurface, in: Capsule())
    }
}

private struct InverseCardTag: View {
    let tag: String

    var body: some View {
        Text(tag)
            .font(.caption2.weight(.medium))
            .foregroundStyle(Color.white.opacity(0.92))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.12), in: Capsule())
    }
}

private extension RecommendationItem {
    var reasonTag: String? {
        let normalized = reason.lowercased()

        if normalized.contains("fantasy") {
            return "Fantasy"
        }
        if normalized.contains("literary") {
            return "Literary"
        }
        if normalized.contains("completion") {
            return "High Finish Rate"
        }
        if normalized.contains("immersive") {
            return "Immersive"
        }
        if normalized.contains("similar") {
            return "Because You Read"
        }

        return nil
    }
}
