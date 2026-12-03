import Foundation

/// Writes a zip archive with stored (not compressed) entries. The report
/// files are small text, so this is enough, and it needs no external tool.
public enum StoredZip {
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var data: Data

        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    public static func archive(_ entries: [Entry], date: Date = Date()) -> Data {
        let (dosTime, dosDate) = dosDateTime(date)
        var body = Data()
        var directory = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(body.count)
            // Local file header.
            body.append(le32: 0x0403_4B50)
            body.append(le16: 20)          // version needed
            body.append(le16: 0x0800)      // UTF-8 names
            body.append(le16: 0)           // stored
            body.append(le16: dosTime)
            body.append(le16: dosDate)
            body.append(le32: crc)
            body.append(le32: size)
            body.append(le32: size)
            body.append(le16: UInt16(name.count))
            body.append(le16: 0)
            body.append(name)
            body.append(entry.data)
            // Central directory record.
            directory.append(le32: 0x0201_4B50)
            directory.append(le16: 0x0314) // made by: Unix, 2.0
            directory.append(le16: 20)
            directory.append(le16: 0x0800)
            directory.append(le16: 0)
            directory.append(le16: dosTime)
            directory.append(le16: dosDate)
            directory.append(le32: crc)
            directory.append(le32: size)
            directory.append(le32: size)
            directory.append(le16: UInt16(name.count))
            directory.append(le16: 0)      // extra
            directory.append(le16: 0)      // comment
            directory.append(le16: 0)      // disk
            directory.append(le16: 0)      // internal attributes
            directory.append(le32: 0o100644 << 16)
            directory.append(le32: offset)
            directory.append(name)
        }
        var end = Data()
        end.append(le32: 0x0605_4B50)
        end.append(le16: 0)
        end.append(le16: 0)
        end.append(le16: UInt16(entries.count))
        end.append(le16: UInt16(entries.count))
        end.append(le32: UInt32(directory.count))
        end.append(le32: UInt32(body.count))
        end.append(le16: 0)
        return body + directory + end
    }

    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year = max((c.year ?? 1980) - 1980, 0)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append(le32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
