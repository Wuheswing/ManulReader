import Foundation
import CoreFoundation

/// Alignment-safe little-endian integer readers over `Data` to avoid ARM64 misaligned pointer traps.
extension Data {
    func readUInt16LE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let idx = startIndex + offset
        let b0 = UInt16(self[idx])
        let b1 = UInt16(self[idx + 1])
        return b0 | (b1 << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let idx = startIndex + offset
        let b0 = UInt32(self[idx])
        let b1 = UInt32(self[idx + 1])
        let b2 = UInt32(self[idx + 2])
        let b3 = UInt32(self[idx + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    func readUInt64LE(at offset: Int) -> UInt64? {
        guard let low = readUInt32LE(at: offset),
              let high = readUInt32LE(at: offset + 4) else {
            return nil
        }
        return UInt64(low) | (UInt64(high) << 32)
    }

    func safeSlice(offset: Int, length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset + length <= count else { return nil }
        let start = startIndex + offset
        return Data(self[start..<(start + length)])
    }
}

extension String {
    /// Decodes ZIP entry filenames safely, falling back to GB18030 (Windows Chinese archives)
    /// and Shift-JIS (Japanese manga archives) when the UTF-8 flag bit (1 << 11) is unset.
    static func decodeArchiveFileName(_ bytes: Data, isUTF8FlagSet: Bool) -> String {
        if isUTF8FlagSet, let utf8 = String(data: bytes, encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: bytes, encoding: .utf8) {
            return utf8
        }

        let gbEncodingValue = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let gbEncoding = String.Encoding(rawValue: gbEncodingValue)
        if let gb = String(data: bytes, encoding: gbEncoding) {
            return gb
        }

        if let sjis = String(data: bytes, encoding: .shiftJIS) {
            return sjis
        }

        return String(data: bytes, encoding: .isoLatin1) ?? ""
    }
}
