import Foundation

/// Reads the `Host` header from the first bytes of an HTTP/1 connection.
/// The proxy relays the bytes unchanged, so it needs only this one header.
public enum LocalDomainRequestHead {
    /// The largest request head the proxy reads before it answers 431.
    public static let maxHeadSize = 64 * 1024

    public enum Result: Equatable, Sendable {
        /// The head is not complete yet: read more bytes.
        case incomplete
        /// The head is larger than ``maxHeadSize``.
        case tooLarge
        /// The head is complete. `host` is nil when the header is missing.
        case complete(host: String?)
    }

    /// Looks for the end of the head (`CRLF CRLF`, or `LF LF` from lax
    /// clients) and reads the first `Host` header in it.
    public static func parse<Bytes: Collection>(_ bytes: Bytes) -> Result where Bytes.Element == UInt8 {
        let data = Array(bytes)
        guard let end = headEnd(data) else {
            return data.count > maxHeadSize ? .tooLarge : .incomplete
        }
        if end > maxHeadSize { return .tooLarge }
        let text = String(decoding: data[..<end], as: UTF8.self)
        let lines = text.split(omittingEmptySubsequences: true) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            if name.caseInsensitiveCompare("host") == .orderedSame {
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return .complete(host: value.isEmpty ? nil : value)
            }
        }
        return .complete(host: nil)
    }

    /// The index just after the blank line that ends the head, or nil.
    static func headEnd(_ data: [UInt8]) -> Int? {
        guard data.count >= 2 else { return nil }
        var i = 0
        while i < data.count - 1 {
            if data[i] == 0x0A {
                if data[i + 1] == 0x0A { return i + 2 }
                if data[i + 1] == 0x0D, i + 2 < data.count, data[i + 2] == 0x0A { return i + 3 }
            }
            i += 1
        }
        return nil
    }

    /// A small complete response with `Connection: close`.
    public static func response(status: Int, reason: String, body: String) -> String {
        let payload = Array(body.utf8)
        return "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(payload.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
            + body
    }

    /// The HTML page of an error response. `message` is already localized.
    public static func errorPage(title: String, message: String) -> String {
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>\(escape(title))</title>"
            + "<style>body{font:15px -apple-system,sans-serif;margin:3em;color:#333}"
            + "@media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}}</style></head>"
            + "<body><h1>\(escape(title))</h1><p>\(escape(message))</p></body></html>"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
