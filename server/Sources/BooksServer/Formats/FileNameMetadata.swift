import Foundation

/// Best-effort title, author and year from a file name, for files whose own metadata is missing or useless.
/// Handles the common shapes: "Author - Title - Year", "Last, First - Title [tags]", "Title ( Site )",
/// and "First_Last_Title_Year".
enum FileNameMetadata {
    static func parse(_ fileName: String) -> BookMetadata {
        var name = fileName
        for suffix in [".fb2.zip", ".epub", ".pdf", ".fb2"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }
        // Drop bracketed tags: "[v1.3 PROPER]", "( PDFDrive )", "(Библиотека Сбербанка)".
        name = name.replacingOccurrences(of: #"\s*[\[(][^\])]*[\])]"#, with: "", options: .regularExpression)

        var year: String?
        if let match = name.range(of: #"(?:^|[\s_\-])((?:1[5-9]|20)\d\d)$"#, options: .regularExpression) {
            year = String(name[match].trimmingCharacters(in: CharacterSet(charactersIn: " _-")))
            name.removeSubrange(match)
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: " _-"))
        }

        let parts = name.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count >= 2 {
            let authors = splitAuthors(parts[0])
            let subtitle = parts.count > 2 ? parts[2...].joined(separator: " - ") : nil
            return BookMetadata(title: parts[1], subtitle: subtitle, authors: authors, published: year)
        }
        if !name.contains(" "), name.contains("_") {
            // "William_James_The_Varieties_Of_Religious_Experience" — guess a two-word author.
            let words = name.split(separator: "_").map(String.init)
            if words.count > 3, words[0].first?.isUppercase == true, words[1].first?.isUppercase == true {
                return BookMetadata(title: words[2...].joined(separator: " "), authors: [words[0] + " " + words[1]],
                                    published: year)
            }
            return BookMetadata(title: words.joined(separator: " "), published: year)
        }
        return BookMetadata(title: name.trimmingCharacters(in: .whitespaces), published: year)
    }

    /// "Kurzweil, Ray" → ["Ray Kurzweil"]; "Д.Аджемоглу, Дж.А.Робинсон" → two authors.
    static func splitAuthors(_ text: String) -> [String] {
        let pieces = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if pieces.count == 2, !pieces[0].contains(" "), !pieces[1].contains("."), !pieces[1].contains(" ") {
            return [pieces[1] + " " + pieces[0]]
        }
        return pieces.map { $0.replacingOccurrences(of: #"\.(?=\p{L})"#, with: ". ", options: .regularExpression) }
    }
}
