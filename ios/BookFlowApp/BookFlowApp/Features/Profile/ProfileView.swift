import SwiftUI

struct ProfileView: View {
    let environment: AppEnvironment

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var goal: ReadingGoal?
    @State private var profile = UserPreferenceProfile.empty

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                goalCard
                preferencesCard
                settingsCard
            }
            .padding(.horizontal, BookflowLayout.pageMargin(horizontalSizeClass))
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .bookflowPageBackground()
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        // Runs each time Profile appears, so a book just finished counts right away.
        .task {
            goal = try? await environment.goalsRepository.fetchCurrentGoal()
            profile = (try? await environment.profileRepository.fetchPreferences()) ?? .empty
        }
    }

    private var goalCard: some View {
        profileCard(title: environment.session.currentUser?.displayName ?? "Profile") {
            if let goal {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(goal.booksCompleted) of \(goal.booksTarget) books")
                        .font(.system(size: 26, weight: .bold, design: .rounded))

                    ProgressView(value: Double(min(goal.booksCompleted, goal.booksTarget)), total: Double(goal.booksTarget))
                        .tint(Color.bookflowGreen)

                    Stepper(value: targetBinding(for: goal), in: 1...365) {
                        Text("Yearly goal: \(goal.booksTarget) books")
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("profile-goal-stepper")
                }
            } else {
                Text("No goal set")
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func targetBinding(for goal: ReadingGoal) -> Binding<Int> {
        Binding(
            get: { goal.booksTarget },
            set: { newTarget in
                self.goal?.booksTarget = newTarget
                Task {
                    if let updated = try? await environment.goalsRepository.updateTarget(newTarget) {
                        self.goal = updated
                    }
                }
            }
        )
    }

    private var preferencesCard: some View {
        profileCard(title: "Preferences") {
            VStack(alignment: .leading, spacing: 14) {
                preferenceLine(title: "Favorite genres", value: profile.favoriteGenres.map(\.name).joined(separator: ", "))
                preferenceLine(title: "Favorite authors", value: profile.favoriteAuthors.map(\.name).joined(separator: ", "))
                preferenceLine(title: "Reading pace", value: profile.readingPace.title)
            }
        }
    }

    private var settingsCard: some View {
        profileCard(title: "App") {
            NavigationLink {
                ServerSettingsView()
            } label: {
                HStack {
                    Text("Home library")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("profile-home-library")

            NavigationLink {
                SettingsView(session: environment.session)
            } label: {
                HStack {
                    Text("Settings")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func profileCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 22, weight: .bold, design: .rounded))

            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.bookflowSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.bookflowSurfaceStroke, lineWidth: 1)
        )
    }

    private func preferenceLine(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "Not set" : value)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
        }
    }
}

private struct SettingsView: View {
    @Bindable var session: SessionStore

    var body: some View {
        List {
            Section("Home") {
                Toggle("Show reading rhythm", isOn: $session.showWeeklyRhythm)
                    .accessibilityIdentifier("showReadingRhythm")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
