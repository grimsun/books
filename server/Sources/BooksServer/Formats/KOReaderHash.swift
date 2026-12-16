import Crypto
import Foundation

/// KOReader's `partialMD5` (frontend/util.lua), which KOReader and Readest use as the document ID for sync.
///
/// It hashes 1 KiB samples at offsets `1024 << (2 * i)` for i in -1...10, stopping at the end of the file.
/// LuaJIT masks shift counts to 5 bits, so i = -1 shifts by 30 and the 32-bit result is 0: the first sample
/// is at offset 0.
enum KOReaderHash {
    static func partialMD5(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var md5 = Insecure.MD5()
        for offset in offsets where offset < size {
            try handle.seek(toOffset: offset)
            guard let sample = try handle.read(upToCount: 1024), !sample.isEmpty else { break }
            md5.update(data: sample)
        }
        return hex(md5.finalize())
    }

    static let offsets: [UInt64] = [0] + (0...10).map { UInt64(1024) << (2 * UInt64($0)) }

    /// KOReader's "filename" document method: MD5 of the file name.
    static func fileNameMD5(_ fileName: String) -> String {
        hex(Insecure.MD5.hash(data: Data(fileName.utf8)))
    }

    /// KOReader sends `x-auth-key: md5(password)`.
    static func userKey(forPassword password: String) -> String {
        hex(Insecure.MD5.hash(data: Data(password.utf8)))
    }

    private static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
