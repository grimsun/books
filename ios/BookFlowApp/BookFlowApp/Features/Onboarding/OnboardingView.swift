import SwiftUI

struct OnboardingView: View {
    let environment: AppEnvironment

    @State private var selectedGenres = Set<Genre>()
    @State private var selectedAuthors = Set<Author>()
    @State private var readingPace: ReadingPace = .moderate
    @State private var isSigningIn = false
    @State private var errorMessage: String?

    private let availableGenres = [MockSeedData.fantasy, MockSeedData.literary, MockSeedData.sciFi, MockSeedData.classics]
    private let availableAuthors = [MockSeedData.leGuin, MockSeedData.butler, MockSeedData.murakami, MockSeedData.martel]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Bookflow")
                    .font(.largeTitle.bold())

                Text("Track what you read and get recommendations that feel tailored, not generic.")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                sectionTitle("Favorite genres")
                FlowLayout(items: availableGenres, selection: $selectedGenres)

                sectionTitle("Favorite authors")
                FlowLayout(items: availableAuthors, selection: $selectedAuthors)

                sectionTitle("Reading pace")
                Picker("Reading pace", selection: $readingPace) {
                    ForEach(ReadingPace.allCases) { pace in
                        Text(pace.title).tag(pace)
                    }
                }
                .pickerStyle(.segmented)

                Button(isSigningIn ? "Signing In..." : "Continue") {
                    Task { await continueFlow() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSigningIn)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding()
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .navigationBarBackButtonHidden(true)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
    }

    @MainActor
    private func continueFlow() async {
        isSigningIn = true
        defer { isSigningIn = false }

        errorMessage = nil
        do {
            let user = try await environment.authRepository.signInPlaceholder()
            let profile = UserPreferenceProfile(
                favoriteGenres: availableGenres.filter { selectedGenres.contains($0) },
                favoriteAuthors: availableAuthors.filter { selectedAuthors.contains($0) },
                dislikedGenres: [],
                readingPace: readingPace
            )
            try await environment.profileRepository.updatePreferences(profile)
            environment.session.currentUser = user
            environment.session.hasCompletedOnboarding = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private protocol FlowSelectable: Identifiable, Hashable {
    var name: String { get }
}

extension Genre: FlowSelectable {}
extension Author: FlowSelectable {}

private struct FlowLayout<Item: FlowSelectable>: View {
    let items: [Item]
    @Binding var selection: Set<Item>

    var body: some View {
        WrappingStack(spacing: 12) {
            ForEach(items) { item in
                Button(item.name) {
                    if selection.contains(item) {
                        selection.remove(item)
                    } else {
                        selection.insert(item)
                    }
                }
                .buttonStyle(.bordered)
                .tint(selection.contains(item) ? .accentColor : .secondary)
            }
        }
    }
}

/// Lays out chips left to right at their natural width, wrapping onto new lines, so they line up
/// with the headings instead of sitting centred in grid cells.
private struct WrappingStack: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
