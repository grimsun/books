import Crypto
import Foundation
import Logging

struct ScanReport: Sendable, Equatable {
    var added = 0
    var updated = 0
    var moved = 0
    var removed = 0
    var unchanged = 0
    var failed: [String] = []
    /// True when removals were skipped because the library looked unavailable.
    var skippedRemovals = false
}

/// Walks a library folder and keeps the catalogue in step with it.
struct LibraryScanner: Sendable {
    let store: LibraryStore
    var logger = Logger(label: "books.scanner")

    func scan(_ library: Library) async throws -> ScanReport {
        var report = ScanReport()
        let existing = try await store.books(inLibrary: library.id)
        var byPath = Dictionary(existing.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })
        let files = Self.bookFiles(in: library.root)

        guard !files.isEmpty || existing.isEmpty else {
            // An unmounted share looks like an empty folder. Never treat that as "every book was deleted".
            logger.warning("Library \(library.name) has no readable books at \(library.root.path); keeping the catalogue")
            report.skippedRemovals = true
            report.unchanged = existing.count
            return report
        }

        var seen = Set<String>()
        var pending: [(relativePath: String, url: URL, format: BookFormat, size: Int64, modified: Date)] = []
        for file in files {
            let previous = byPath[file.relativePath]
            if let previous, previous.sizeBytes == file.size, abs(previous.fileModified.timeIntervalSince(file.modified)) < 1 {
                seen.insert(previous.id)
                report.unchanged += 1
            } else {
                pending.append(file)
            }
        }

        // Books whose file disappeared from their old path; a pending file with the same hash is the same book, moved.
        var vanished = Dictionary(
            existing.filter { book in !files.contains { $0.relativePath == book.relativePath } }.map { ($0.koreaderHash, $0) },
            uniquingKeysWith: { first, _ in first })

        for file in pending {
            do {
                let hash = try KOReaderHash.partialMD5(of: file.url)
                let metadata = Self.metadata(for: file.url, format: file.format)
                let now = Date()
                var book: Book
                if let previous = byPath[file.relativePath] {
                    book = previous
                    report.updated += 1
                } else if let moved = vanished.removeValue(forKey: hash) {
                    book = moved
                    byPath[moved.relativePath] = nil
                    report.moved += 1
                } else {
                    book = Book(id: Self.stableID(library: library.id, path: file.relativePath), libraryID: library.id,
                                relativePath: file.relativePath, format: file.format, sizeBytes: 0, fileModified: now,
                                metadata: metadata, koreaderHash: hash, addedAt: now, updatedAt: now)
                    report.added += 1
                }
                book.relativePath = file.relativePath
                book.format = file.format
                book.sizeBytes = file.size
                book.fileModified = file.modified
                book.metadata = metadata
                book.koreaderHash = hash
                book.updatedAt = now
                try await store.upsertBook(book)
                seen.insert(book.id)
            } catch {
                logger.error("Could not add \(file.relativePath): \(error)")
                report.failed.append(file.relativePath)
            }
        }

        for book in existing where !seen.contains(book.id) {
            try await store.deleteBook(id: book.id)
            report.removed += 1
        }
        return report
    }

    static func bookFiles(in root: URL) -> [(relativePath: String, url: URL, format: BookFormat, size: Int64, modified: Date)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let rootPath = root.standardizedFileURL.path
        var files: [(String, URL, BookFormat, Int64, Date)] = []
        for case let url as URL in enumerator {
            guard let format = BookFormat(fileName: url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : url.lastPathComponent
            files.append((relative, url, format, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }
        return files.sorted { $0.0 < $1.0 }
    }

    /// What the file says about itself, filled in from its name where the file is silent or unhelpful.
    static func metadata(for url: URL, format: BookFormat) -> BookMetadata {
        let fromName = FileNameMetadata.parse(url.lastPathComponent)
        var embedded: BookMetadata?
        switch format {
        case .epub: embedded = try? EPUBReader.metadata(of: url)
        case .fb2, .fb2zip: embedded = (try? FictionBook(url: url))?.metadata
        case .pdf: embedded = PDFReader.metadata(of: url)
        }
        guard var metadata = embedded else { return fromName }
        metadata.title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        metadata.authors = metadata.authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let stem = (url.lastPathComponent as NSString).deletingPathExtension
        if !isUsefulTitle(metadata.title) || LibraryStore.normalize(metadata.title) == LibraryStore.normalize(stem) {
            metadata.title = fromName.title
            metadata.subtitle = metadata.subtitle ?? fromName.subtitle
        }
        // PDF Info dictionaries often carry a scanner's or uploader's name; a deliberate
        // "Author - Title" file name is the better source.
        if metadata.authors.isEmpty || (format == .pdf && !fromName.authors.isEmpty) { metadata.authors = fromName.authors }
        if metadata.published == nil { metadata.published = fromName.published }
        return metadata
    }

    static func isUsefulTitle(_ title: String) -> Bool {
        let lowered = title.lowercased().trimmingCharacters(in: .whitespaces)
        guard lowered.count > 1 else { return false }
        let junk = ["untitled", "unknown", "microsoft word", ".doc", ".pdf", "adobe", "titlepage", "title page", "cover"]
        return !junk.contains { lowered.contains($0) }
    }

    static func stableID(library: String, path: String) -> String {
        let digest = SHA256.hash(data: Data((library + "/" + path).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
