import SwiftUI

extension Color {
    static let bookflowGreen = Color(red: 0.22, green: 0.45, blue: 0.29)
    static let bookflowSage = Color(red: 0.84, green: 0.91, blue: 0.82)
    static let bookflowCream = Color(red: 0.99, green: 0.97, blue: 0.94)
}

extension LinearGradient {
    static let bookflowPage = LinearGradient(
        colors: [
            .bookflowCream,
            Color(red: 0.94, green: 0.96, blue: 0.92),
            Color(red: 0.95, green: 0.95, blue: 0.90)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

extension View {
    func bookflowPageBackground() -> some View {
        background(LinearGradient.bookflowPage.ignoresSafeArea())
    }
}

/// Capsule filter chip shared by the Library shelves and Home moods.
struct SelectableChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(isSelected ? Color.bookflowGreen : Color.white.opacity(0.72)))
                .overlay(Capsule().stroke(Color.white.opacity(0.65), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }
}

/// Compact cover-and-text row used by grouped book lists.
struct ListBookRow: View {
    let book: Book

    var body: some View {
        HStack(spacing: 12) {
            RemoteCoverView(url: book.coverURL, width: 56, height: 82)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(book.authorLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(book.genres.map(\.name).joined(separator: " • "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}
