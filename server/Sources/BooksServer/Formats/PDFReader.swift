import Foundation

/// PDF metadata and first-page covers. Uses Poppler's `pdfinfo` and `pdftoppm` when they are installed
/// (the server's container image has them); otherwise reads what it can from the file's Info dictionary.
enum PDFReader {
    static func metadata(of url: URL) -> BookMetadata? {
        if let info = Poppler.info(url) { return info }
        return infoDictionary(url)
    }

    static func cover(of url: URL, height: Int = 900) -> CoverImage? {
        Poppler.firstPage(url, height: height).map { CoverImage(data: $0, mediaType: "image/jpeg") }
    }

    /// Reads `/Title` and `/Author` from the uncompressed Info dictionary near the end (or start) of the file.
    static func infoDictionary(_ url: URL) -> BookMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 256 * 1024
        var chunks: [Data] = []
        try? handle.seek(toOffset: size > window ? size - window : 0)
        if let tail = try? handle.readToEnd() { chunks.append(tail) }
        try? handle.seek(toOffset: 0)
        if let head = try? handle.read(upToCount: Int(window)) { chunks.append(head) }

        for chunk in chunks {
            let title = string(for: "/Title", in: chunk)
            let author = string(for: "/Author", in: chunk)
            if let title, !title.isEmpty {
                return BookMetadata(title: title, authors: author.map { [$0] } ?? [])
            }
        }
        return nil
    }

    /// The last literal `( … )` or hex `< … >` string following `key`, decoded from PDFDocEncoding or UTF-16BE.
    static func string(for key: String, in data: Data) -> String? {
        let bytes = [UInt8](data)
        let keyBytes = [UInt8](key.utf8)
        var found: String?
        var index = 0
        while index + keyBytes.count < bytes.count {
            guard bytes[index] == keyBytes[0], Array(bytes[index..<index + keyBytes.count]) == keyBytes else {
                index += 1
                continue
            }
            var cursor = index + keyBytes.count
            // The key must end here (so /Title doesn't match /TitleSort).
            if cursor < bytes.count, (bytes[cursor] >= 0x41 && bytes[cursor] <= 0x7A) { index = cursor; continue }
            while cursor < bytes.count, bytes[cursor] == 0x20 || bytes[cursor] == 0x0A || bytes[cursor] == 0x0D { cursor += 1 }
            guard cursor < bytes.count else { break }
            if bytes[cursor] == 0x28, let (raw, end) = literal(bytes, from: cursor) {
                found = decode(raw)
                index = end
            } else if bytes[cursor] == 0x3C, let (raw, end) = hexString(bytes, from: cursor) {
                found = decode(raw)
                index = end
            } else {
                index = cursor
            }
        }
        return found?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func literal(_ bytes: [UInt8], from start: Int) -> ([UInt8], Int)? {
        var output: [UInt8] = []
        var depth = 0
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x28:
                depth += 1
                if depth > 1 { output.append(byte) }
            case 0x29:
                depth -= 1
                if depth == 0 { return (output, index + 1) }
                output.append(byte)
            case 0x5C where index + 1 < bytes.count:
                index += 1
                let next = bytes[index]
                switch next {
                case 0x6E: output.append(0x0A)
                case 0x72: output.append(0x0D)
                case 0x74: output.append(0x09)
                case 0x30...0x37:
                    var value = Int(next - 0x30)
                    for _ in 0..<2 where index + 1 < bytes.count && (0x30...0x37).contains(bytes[index + 1]) {
                        index += 1
                        value = value * 8 + Int(bytes[index] - 0x30)
                    }
                    output.append(UInt8(value & 0xFF))
                case 0x0A, 0x0D: break
                default: output.append(next)
                }
            default:
                output.append(byte)
            }
            index += 1
        }
        return nil
    }

    private static func hexString(_ bytes: [UInt8], from start: Int) -> ([UInt8], Int)? {
        guard start + 1 < bytes.count, bytes[start + 1] != 0x3C else { return nil }  // `<<` starts a dictionary
        var digits: [UInt8] = []
        var index = start + 1
        while index < bytes.count, bytes[index] != 0x3E {
            if let value = hexValue(bytes[index]) { digits.append(value) }
            index += 1
        }
        guard index < bytes.count else { return nil }
        if digits.count % 2 == 1 { digits.append(0) }
        let output = stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
        return (output, index + 1)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x37
        case 0x61...0x66: return byte - 0x57
        default: return nil
        }
    }

    private static func decode(_ raw: [UInt8]) -> String {
        if raw.count >= 2, raw[0] == 0xFE, raw[1] == 0xFF {
            return String(data: Data(raw.dropFirst(2)), encoding: .utf16BigEndian) ?? ""
        }
        if raw.count >= 3, raw[0] == 0xEF, raw[1] == 0xBB, raw[2] == 0xBF {
            return String(decoding: raw.dropFirst(3), as: UTF8.self)
        }
        return String(data: Data(raw), encoding: .isoLatin1) ?? ""
    }
}

/// Runs Poppler's command-line tools when they are available.
enum Poppler {
    static func info(_ url: URL) -> BookMetadata? {
        guard let output = run("pdfinfo", ["-enc", "UTF-8", url.path]) else { return nil }
        var fields: [String: String] = [:]
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var metadata = BookMetadata(title: fields["Title"] ?? "")
        metadata.authors = (fields["Author"]?.nilIfEmpty).map { [$0] } ?? []
        metadata.pageCount = fields["Pages"].flatMap { Int($0) }
        metadata.subjects = fields["Keywords"]?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        return metadata
    }

    static func firstPage(_ url: URL, height: Int) -> Data? {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output.appendingPathExtension("jpg")) }
        guard run("pdftoppm", ["-jpeg", "-jpegopt", "quality=85", "-f", "1", "-l", "1", "-singlefile",
                               "-scale-to-y", String(height), "-scale-to-x", "-1", url.path, output.path]) != nil else { return nil }
        return try? Data(contentsOf: output.appendingPathExtension("jpg"))
    }

    static func executable(_ name: String) -> URL? {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/usr/local/bin").split(separator: ":")
        return paths.map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Data? {
        guard let executable = executable(tool) else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
