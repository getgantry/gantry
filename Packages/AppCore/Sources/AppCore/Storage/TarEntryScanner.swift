import Foundation

/// Reads tar headers from a stream in pieces, without the file data, and
/// finds the first entry that makes a volume "not empty".
public struct TarEntryScanner: Sendable {
    private var buffer = Data()
    /// Bytes of file data (with padding) still to skip.
    private var skip = 0
    private var ended = false
    public private(set) var names: [String] = []

    public init() {}

    /// Adds bytes. Returns true as soon as an entry other than the root and
    /// `lost+found` was seen.
    public mutating func consume(_ data: Data) -> Bool {
        buffer.append(data)
        while !ended {
            if skip > 0 {
                let drop = min(skip, buffer.count)
                buffer.removeFirst(drop)
                skip -= drop
                if skip > 0 { return false }
            }
            guard buffer.count >= 512 else { return false }
            let header = Data(buffer.prefix(512))
            buffer.removeFirst(512)
            if header.allSatisfy({ $0 == 0 }) { ended = true; break }
            let name = Self.string(header, 0, 100)
            let prefix = Self.string(header, 345, 155)
            let size = Int(Self.string(header, 124, 12).trimmingCharacters(in: .whitespaces), radix: 8) ?? 0
            skip = (size + 511) / 512 * 512
            let type = header[header.startIndex + 156]
            // Pax and GNU long-name records describe the next entry.
            if [UInt8(ascii: "x"), UInt8(ascii: "g"), UInt8(ascii: "L"), UInt8(ascii: "K")].contains(type) { continue }
            let full = prefix.isEmpty ? name : prefix + "/" + name
            names.append(full)
            if Self.countsAsContent(full) { return true }
        }
        return false
    }

    /// Entries that an empty volume can hold: the root and `lost+found`.
    public static func countsAsContent(_ name: String) -> Bool {
        var path = name
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.hasPrefix("/") { path.removeFirst() }
        let first = path.split(separator: "/").first.map(String.init) ?? ""
        return !(first.isEmpty || first == "." || first == "lost+found")
    }

    private static func string(_ header: Data, _ offset: Int, _ length: Int) -> String {
        let start = header.startIndex + offset
        let field = header[start..<(start + length)]
        let bytes = field.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}
