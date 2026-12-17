import Foundation

/// The app's own genres, and how raw subjects map onto them: Open Library subjects
/// ("Fantasy fiction", "Detective and mystery stories"), EPUB subjects ("Fiction / Science Fiction / General")
/// and FictionBook genre codes (`sf_fantasy`, `det_classic`, `prose_rus_classic`).
/// Book chips and preference pickers use only these, never a raw subject such as "Birthdays".
nonisolated enum GenreCatalog {
    struct Entry: Sendable {
        let genre: Genre
        /// Matched anywhere in a lowercased subject.
        let phrases: [String]
        /// FictionBook codes, matched exactly.
        let codes: Set<String>
        /// FictionBook code prefixes such as `det_`.
        let codePrefixes: [String]
        /// A subject containing any of these never matches this entry.
        let excluding: [String]
        /// The Open Library subject to search for recommendations in this genre.
        let discoverySubject: String

        init(_ id: String, _ name: String, phrases: [String], codes: Set<String> = [], codePrefixes: [String] = [],
             excluding: [String] = [], discoverySubject: String? = nil) {
            genre = Genre(id: id, name: name)
            self.discoverySubject = discoverySubject ?? name.lowercased()
            self.phrases = phrases
            self.codes = codes
            self.codePrefixes = codePrefixes
            self.excluding = excluding
        }

        func matches(_ subject: String) -> Bool {
            if codes.contains(subject) || codePrefixes.contains(where: subject.hasPrefix) { return true }
            guard !excluding.contains(where: subject.contains) else { return false }
            return phrases.contains(where: subject.contains)
        }
    }

    static let entries: [Entry] = [
        Entry("genre_fantasy", "Fantasy", phrases: ["fantasy", "dragons", "wizards", "magic"],
              codes: ["sf_fantasy", "sf_fantasy_city", "sf_epic", "sf_heroic", "sf_mystic", "fairy_fantasy",
                      "sf_technofantasy", "historical_fantasy", "russian_fantasy", "modern_tale"],
              excluding: ["magic realism", "magical realism"]),
        Entry("genre_scifi", "Science Fiction", phrases: ["science fiction", "sci-fi", "space opera", "cyberpunk",
                                                          "dystopia", "time travel", "post-apocalyptic", "alternative histor"],
              codes: ["sf", "sf_action", "sf_cyberpunk", "sf_detective", "sf_history", "sf_humor", "sf_social",
                      "sf_space", "sf_postapocalyptic", "sf_etc", "sf_litrpg", "popadanec", "hronoopera"]),
        Entry("genre_literary", "Literary Fiction", phrases: ["literary fiction", "psychological fiction", "magic realism",
                                                              "magical realism", "domestic fiction"],
              codes: ["prose", "prose_contemporary", "prose_counter", "prose_magic", "prose_neformatny"]),
        Entry("genre_classics", "Classics", phrases: ["classic"],
              codes: ["prose_classic", "prose_rus_classic", "prose_su_classics", "det_classic", "antique",
                      "antique_european", "antique_russian"], discoverySubject: "classic literature"),
        Entry("genre_mystery", "Mystery", phrases: ["mystery", "detective", "crime", "murder"],
              codePrefixes: ["det_"]),
        Entry("genre_thriller", "Thriller", phrases: ["thriller", "suspense", "espionage", "spy stories"],
              codes: ["thriller", "det_action", "det_espionage", "det_political"]),
        Entry("genre_horror", "Horror", phrases: ["horror", "ghost stories", "vampires"],
              codes: ["sf_horror", "horror"]),
        Entry("genre_romance", "Romance", phrases: ["romance", "love stories"], codePrefixes: ["love_"]),
        Entry("genre_historical", "Historical Fiction", phrases: ["historical fiction"],
              codes: ["prose_history", "adv_history", "historical_fantasy"]),
        Entry("genre_adventure", "Adventure", phrases: ["adventure"], codePrefixes: ["adv_"]),
        Entry("genre_children", "Children's", phrases: ["children's", "juvenile", "picture books", "young adult"],
              codes: ["children"], codePrefixes: ["child_"], discoverySubject: "juvenile fiction"),
        Entry("genre_humor", "Humour", phrases: ["humor", "humour", "comedy", "satire"], codePrefixes: ["humor"], discoverySubject: "humor"),
        Entry("genre_poetry", "Poetry", phrases: ["poetry", "poems"], codePrefixes: ["poetry"]),
        Entry("genre_biography", "Biography & Memoir", phrases: ["biography", "memoir"],
              codes: ["nonf_biography"], discoverySubject: "biography"),
        Entry("genre_history", "History", phrases: ["history"],
              codes: ["sci_history"], excluding: ["history and criticism", "historical fiction", "alternative histor"]),
        Entry("genre_science", "Science", phrases: ["popular science", "physics", "biology", "astronomy",
                                                    "mathematics", "chemistry", "evolution", "neuroscience"],
              codes: ["sci_phys", "sci_math", "sci_biology", "sci_chem", "sci_cosmos", "sci_popular", "sci_tech",
                      "sci_medicine", "sci_geo", "science"], excluding: ["science fiction"], discoverySubject: "popular science"),
        Entry("genre_business", "Business & Economics", phrases: ["economics", "business", "finance", "management"],
              codes: ["sci_economy", "economics", "management", "banking", "popular_business"], discoverySubject: "business"),
        Entry("genre_philosophy", "Philosophy", phrases: ["philosophy"], codes: ["sci_philosophy"]),
        Entry("genre_psychology", "Psychology", phrases: ["psychology", "self-help"],
              codes: ["sci_psychology", "psy_personal", "psy_generic"]),
    ]

    /// Every genre, in display order, for preference pickers.
    static var all: [Genre] { entries.map(\.genre) }

    static func genre(id: String) -> Genre? { entries.first { $0.genre.id == id }?.genre }

    /// The Open Library subject for a genre: the catalog's choice, or the name for genres from elsewhere.
    static func discoverySubject(for genre: Genre) -> String {
        entries.first { $0.genre.id == genre.id }?.discoverySubject ?? genre.name.lowercased()
    }

    /// The catalog genres the subjects point at, most-cited first (ties in catalog order), at most `limit`.
    static func genres(for subjects: [String], limit: Int = 3) -> [Genre] {
        var hits: [Int: (count: Int, firstSubject: Int)] = [:]
        for (subjectIndex, raw) in subjects.enumerated() {
            let subject = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !subject.isEmpty else { continue }
            for (entryIndex, entry) in entries.enumerated() where entry.matches(subject) {
                let previous = hits[entryIndex]
                hits[entryIndex] = ((previous?.count ?? 0) + 1, previous?.firstSubject ?? subjectIndex)
            }
        }
        return hits.sorted { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
            if lhs.value.firstSubject != rhs.value.firstSubject { return lhs.value.firstSubject < rhs.value.firstSubject }
            return lhs.key < rhs.key
        }
        .prefix(limit)
        .map { entries[$0.key].genre }
    }
}
