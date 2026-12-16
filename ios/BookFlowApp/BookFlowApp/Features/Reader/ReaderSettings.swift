import Foundation
import Observation
import ReadiumNavigator
import SwiftUI

/// Reading appearance, shared by every book and saved on the device.
@Observable
@MainActor
final class ReaderSettings {
    enum Appearance: String, CaseIterable, Identifiable {
        case light, sepia, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        var readiumTheme: ReadiumNavigator.Theme {
            switch self {
            case .light: return .light
            case .sepia: return .sepia
            case .dark: return .dark
            }
        }

        var background: SwiftUI.Color {
            switch self {
            case .light: return .white
            case .sepia: return SwiftUI.Color(red: 0.98, green: 0.94, blue: 0.86)
            case .dark: return SwiftUI.Color(red: 0.0, green: 0.0, blue: 0.0)
            }
        }

        var foreground: SwiftUI.Color {
            switch self {
            case .light: return .black
            case .sepia: return SwiftUI.Color(red: 0.25, green: 0.18, blue: 0.10)
            case .dark: return SwiftUI.Color(white: 0.85)
            }
        }

        var colorScheme: ColorScheme { self == .dark ? .dark : .light }
    }

    enum Typeface: String, CaseIterable, Identifiable {
        case original, serif, sans
        var id: String { rawValue }
        var title: String {
            switch self {
            case .original: return "Book"
            case .serif: return "Serif"
            case .sans: return "Sans"
            }
        }

        var fontFamily: FontFamily? {
            switch self {
            case .original: return nil
            case .serif: return .serif
            case .sans: return .sansSerif
            }
        }
    }

    var appearance: Appearance { didSet { save() } }
    var typeface: Typeface { didSet { save() } }
    /// Readium font size: 1.0 is the publisher's size.
    var fontSize: Double { didSet { save() } }
    var lineHeight: Double { didSet { save() } }
    var pageMargins: Double { didSet { save() } }
    /// Scroll continuously instead of turning pages.
    var scroll: Bool { didSet { save() } }
    /// Two pages side by side in landscape (PDF and fixed-layout EPUB, and columns for reflowable EPUB).
    var twoPagesInLandscape: Bool { didSet { save() } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .light
        typeface = Typeface(rawValue: defaults.string(forKey: Keys.typeface) ?? "") ?? .original
        fontSize = defaults.object(forKey: Keys.fontSize) as? Double ?? 1.0
        lineHeight = defaults.object(forKey: Keys.lineHeight) as? Double ?? 1.4
        pageMargins = defaults.object(forKey: Keys.pageMargins) as? Double ?? 1.0
        scroll = defaults.bool(forKey: Keys.scroll)
        twoPagesInLandscape = defaults.object(forKey: Keys.twoPages) as? Bool ?? true
    }

    var epubPreferences: EPUBPreferences {
        EPUBPreferences(
            columnCount: twoPagesInLandscape ? .auto : .one,
            fontFamily: typeface.fontFamily,
            fontSize: fontSize,
            lineHeight: typeface == .original ? nil : lineHeight,
            pageMargins: pageMargins,
            publisherStyles: typeface == .original,
            scroll: scroll,
            spread: twoPagesInLandscape ? .auto : .never,
            theme: appearance.readiumTheme
        )
    }

    var pdfPreferences: PDFPreferences {
        PDFPreferences(
            backgroundColor: ReadiumNavigator.Color(uiColor: UIColor(appearance.background)),
            scroll: scroll,
            spread: twoPagesInLandscape ? .auto : .never
        )
    }

    private func save() {
        defaults.set(appearance.rawValue, forKey: Keys.appearance)
        defaults.set(typeface.rawValue, forKey: Keys.typeface)
        defaults.set(fontSize, forKey: Keys.fontSize)
        defaults.set(lineHeight, forKey: Keys.lineHeight)
        defaults.set(pageMargins, forKey: Keys.pageMargins)
        defaults.set(scroll, forKey: Keys.scroll)
        defaults.set(twoPagesInLandscape, forKey: Keys.twoPages)
    }

    private enum Keys {
        static let appearance = "reader.appearance"
        static let typeface = "reader.typeface"
        static let fontSize = "reader.fontSize"
        static let lineHeight = "reader.lineHeight"
        static let pageMargins = "reader.pageMargins"
        static let scroll = "reader.scroll"
        static let twoPages = "reader.twoPagesInLandscape"
    }
}
