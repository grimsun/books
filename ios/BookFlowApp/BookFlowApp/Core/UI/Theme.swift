import SwiftUI

import UIKit

extension Color {
    /// A color with separate light and dark appearances.
    nonisolated static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    nonisolated static let bookflowGreen = adaptive(
        light: UIColor(red: 0.22, green: 0.45, blue: 0.29, alpha: 1),
        dark: UIColor(red: 0.45, green: 0.72, blue: 0.53, alpha: 1))
    nonisolated static let bookflowSage = adaptive(
        light: UIColor(red: 0.84, green: 0.91, blue: 0.82, alpha: 1),
        dark: UIColor(red: 0.20, green: 0.28, blue: 0.22, alpha: 1))
    nonisolated static let bookflowCream = adaptive(
        light: UIColor(red: 0.99, green: 0.97, blue: 0.94, alpha: 1),
        dark: UIColor(red: 0.07, green: 0.08, blue: 0.07, alpha: 1))
    /// Translucent card fill on the page background.
    nonisolated static let bookflowSurface = adaptive(
        light: UIColor(white: 1, alpha: 0.72),
        dark: UIColor(white: 1, alpha: 0.07))
    /// Hairline border around cards.
    nonisolated static let bookflowSurfaceStroke = adaptive(
        light: UIColor(white: 1, alpha: 0.7),
        dark: UIColor(white: 1, alpha: 0.10))
}

extension LinearGradient {
    nonisolated static let bookflowPage = LinearGradient(
        colors: [
            .bookflowCream,
            .adaptive(light: UIColor(red: 0.94, green: 0.96, blue: 0.92, alpha: 1),
                      dark: UIColor(red: 0.08, green: 0.10, blue: 0.09, alpha: 1)),
            .adaptive(light: UIColor(red: 0.95, green: 0.95, blue: 0.90, alpha: 1),
                      dark: UIColor(red: 0.06, green: 0.07, blue: 0.06, alpha: 1))
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// Page margins shared by every screen: iPhone-tight in compact width, roomier on a full iPad.
enum BookflowLayout {
    static func pageMargin(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .regular ? 32 : 14
    }

    /// Longest comfortable column for detail text on a wide screen.
    static let readableWidth: CGFloat = 680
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
                .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : Color.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(isSelected ? Color.bookflowGreen : Color.bookflowSurface))
                .overlay(Capsule().stroke(Color.bookflowSurfaceStroke, lineWidth: 1))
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
