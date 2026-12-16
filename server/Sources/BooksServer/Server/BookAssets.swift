import Foundation

/// Covers and reader-ready EPUBs, made on first request and cached on disk.
/// Cache names include the file's modification time, so a changed book gets fresh assets.
actor BookAssets {
    private let coverDirectory: URL
    private let epubDirectory: URL
    private var inFlight: [String: Task<URL?, Error>] = [:]

    init(coverDirectory: URL, epubDirectory: URL) throws {
        self.coverDirectory = coverDirectory
        self.epubDirectory = epubDirectory
        try FileManager.default.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: epubDirectory, withIntermediateDirectories: true)
    }

    struct CachedCover: Sendable {
        let url: URL
        let mediaType: String
        let etag: String
    }

    func cover(for book: Book, in library: Library) async throws -> CachedCover? {
        let stem = "\(book.id)-\(Int64(book.fileModified.timeIntervalSince1970))"
        let missingMarker = coverDirectory.appendingPathComponent(stem + ".none")
        if FileManager.default.fileExists(atPath: missingMarker.path) { return nil }
        for (fileExtension, mediaType) in [("jpg", "image/jpeg"), ("png", "image/png"), ("gif", "image/gif"), ("webp", "image/webp")] {
            let url = coverDirectory.appendingPathComponent(stem + "." + fileExtension)
            if FileManager.default.fileExists(atPath: url.path) { return CachedCover(url: url, mediaType: mediaType, etag: stem) }
        }

        let source = library.root.appendingPathComponent(book.relativePath)
        let format = book.format
        let directory = coverDirectory
        guard let url = try await once("cover-" + stem, {
            let image: CoverImage?
            switch format {
            case .epub: image = try? EPUBReader.cover(of: source)
            case .fb2, .fb2zip: image = (try? FictionBook(url: source))?.cover
            case .pdf: image = PDFReader.cover(of: source)
            }
            guard let image, !image.data.isEmpty else {
                // Don't retry on every request; a changed file gets a new stem and a new attempt.
                try? Data().write(to: missingMarker)
                return nil
            }
            let fileExtension: String
            switch image.mediaType {
            case "image/png": fileExtension = "png"
            case "image/gif": fileExtension = "gif"
            case "image/webp": fileExtension = "webp"
            default: fileExtension = "jpg"
            }
            let url = directory.appendingPathComponent(stem + "." + fileExtension)
            try image.data.write(to: url, options: .atomic)
            return url
        }) else { return nil }
        return CachedCover(url: url, mediaType: EPUBReader.mediaType(forImage: url.path), etag: stem)
    }

    /// The EPUB a Readium client should open: the file itself for EPUBs, a converted copy for FictionBook.
    func readerEPUB(for book: Book, in library: Library) async throws -> URL? {
        let source = library.root.appendingPathComponent(book.relativePath)
        switch book.format {
        case .epub: return source
        case .pdf: return nil
        case .fb2, .fb2zip:
            let stem = "\(book.id)-\(Int64(book.fileModified.timeIntervalSince1970))"
            let target = epubDirectory.appendingPathComponent(stem + ".epub")
            if FileManager.default.fileExists(atPath: target.path) { return target }
            let id = book.id
            let modified = book.fileModified
            return try await once("epub-" + stem) {
                let data = try FictionBook(url: source).epub(identifier: id, modified: modified)
                try data.write(to: target, options: .atomic)
                return target
            }
        }
    }

    /// Runs `work` once per key even when several requests ask at the same time.
    private func once(_ key: String, _ work: @escaping @Sendable () async throws -> URL?) async throws -> URL? {
        if let task = inFlight[key] { return try await task.value }
        let task = Task.detached(priority: .userInitiated) { try await work() }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }
}
