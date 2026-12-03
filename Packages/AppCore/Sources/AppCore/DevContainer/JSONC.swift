import Foundation

/// JSON with comments, as `devcontainer.json` uses it: `//` and `/* */`
/// comments and trailing commas before `}` or `]`.
public enum JSONC {
    public enum ParseError: Error, Equatable, LocalizedError {
        /// A block comment or a string that does not end.
        case unterminated(line: Int)
        /// The JSON parser refused the text after the comments were removed.
        case invalid(line: Int?, message: String)
        case notAnObject

        public var errorDescription: String? {
            switch self {
            case .unterminated(let line):
                String(localized: "A comment or string that starts on line \(line) does not end.", bundle: .module)
            case .invalid(let line?, _):
                String(localized: "The file is not valid JSON near line \(line).", bundle: .module)
            case .invalid(nil, _):
                String(localized: "The file is not valid JSON.", bundle: .module)
            case .notAnObject:
                String(localized: "The file must contain one JSON object.", bundle: .module)
            }
        }
    }

    /// Parses `text` into a top-level object.
    public static func object(_ text: String) throws(ParseError) -> [String: Any] {
        let clean = try strip(text)
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: Data(clean.utf8), options: [.fragmentsAllowed])
        } catch {
            let index = (error as NSError).userInfo["NSJSONSerializationErrorIndex"] as? Int
            throw .invalid(line: index.map { line(at: $0, in: clean) }, message: error.localizedDescription)
        }
        guard let object = value as? [String: Any] else { throw .notAnObject }
        return object
    }

    /// The text with comments replaced by spaces (new lines stay, so line
    /// numbers stay correct) and trailing commas removed.
    public static func strip(_ text: String) throws(ParseError) -> String {
        let chars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        var line = 1
        // Index in `out` of a comma that may be trailing, and what followed it.
        var pendingComma: String.UnicodeScalarView.Index?

        func emit(_ scalar: Unicode.Scalar) {
            if scalar == "\n" { line += 1 }
            out.append(scalar)
        }

        while index < chars.count {
            let c = chars[index]
            let next: Unicode.Scalar? = index + 1 < chars.count ? chars[index + 1] : nil
            if c == "\"" {
                pendingComma = nil
                let start = line
                emit(c)
                index += 1
                var closed = false
                while index < chars.count {
                    let s = chars[index]
                    emit(s)
                    index += 1
                    if s == "\\", index < chars.count {
                        emit(chars[index])
                        index += 1
                    } else if s == "\"" {
                        closed = true
                        break
                    }
                }
                if !closed { throw .unterminated(line: start) }
            } else if c == "/", next == "/" {
                while index < chars.count, chars[index] != "\n" {
                    out.append(" ")
                    index += 1
                }
            } else if c == "/", next == "*" {
                let start = line
                index += 2
                out.append(" ")
                out.append(" ")
                var closed = false
                while index < chars.count {
                    if chars[index] == "*", index + 1 < chars.count, chars[index + 1] == "/" {
                        out.append(" ")
                        out.append(" ")
                        index += 2
                        closed = true
                        break
                    }
                    emit(chars[index] == "\n" ? "\n" : " ")
                    index += 1
                }
                if !closed { throw .unterminated(line: start) }
            } else if c == "," {
                pendingComma = out.endIndex
                emit(c)
                index += 1
            } else if c == "}" || c == "]" {
                if let comma = pendingComma {
                    out.replaceSubrange(comma...comma, with: [" "])
                    pendingComma = nil
                }
                emit(c)
                index += 1
            } else {
                if !(c.properties.isWhitespace) { pendingComma = nil }
                emit(c)
                index += 1
            }
        }
        return String(out)
    }

    private static func line(at utf8Offset: Int, in text: String) -> Int {
        let bytes = Array(text.utf8.prefix(utf8Offset))
        return bytes.reduce(1) { $0 + ($1 == UInt8(ascii: "\n") ? 1 : 0) }
    }
}
