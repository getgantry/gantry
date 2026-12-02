import Foundation

/// What the user chose in the report sheet.
public struct DiagnosticsRedactionOptions: Sendable, Equatable, Hashable {
    /// Show the host names and the computer name instead of `host-N`.
    public var includeHostNames: Bool
    /// Replace IP addresses other than loopback with `<ip>`.
    public var maskIPAddresses: Bool

    public init(includeHostNames: Bool = false, maskIPAddresses: Bool = false) {
        self.includeHostNames = includeHostNames
        self.maskIPAddresses = maskIPAddresses
    }
}

/// Removes secrets and private names from the text of a diagnostics report.
/// The rules are careful, not perfect: the sheet shows the result so that the
/// user is the last check before the text leaves the Mac.
public struct DiagnosticsRedactor: Sendable {
    public static let redacted = "<redacted>"
    public static let maskedIP = "<ip>"
    public static let maskedUser = "<user>"

    /// Host names that are Gantry defaults; masking them only hides the kind.
    static let defaultHostNames: Set<String> = ["local", "apple container", "local docker"]

    public var options: DiagnosticsRedactionOptions
    /// Name to alias, longest name first so that a long name wins over its prefix.
    let aliases: [(name: String, alias: String)]
    let userNames: [String]

    /// - Parameters:
    ///   - hostNames: the names of each host in report order (display name,
    ///     SSH host, other names). Host `i` gets the alias `host-(i+1)`.
    ///   - computerNames: the names of this Mac; their alias is `this-mac`.
    ///   - userNames: the login name and the SSH users; always masked.
    public init(
        options: DiagnosticsRedactionOptions,
        hostNames: [[String]] = [],
        computerNames: [String] = [],
        userNames: [String] = []
    ) {
        self.options = options
        var aliases: [(String, String)] = []
        for (index, names) in hostNames.enumerated() {
            for name in names { aliases.append((name, Self.alias(index))) }
        }
        for name in computerNames {
            aliases.append((name, "this-mac"))
            // `Johns-MacBook-Pro.local` also appears without the domain.
            if name.hasSuffix(".local") { aliases.append((String(name.dropLast(6)), "this-mac")) }
        }
        self.aliases = aliases
            .filter { $0.0.count >= 3 && !Self.defaultHostNames.contains($0.0.lowercased()) }
            .sorted { $0.0.count > $1.0.count }
        self.userNames = Array(Set(userNames.filter { $0.count >= 2 && $0 != "root" })).sorted { $0.count > $1.count }
    }

    public static func alias(_ index: Int) -> String { "host-\(index + 1)" }

    /// Redacts one text. Secrets first, then names, then (as an option) IPs.
    public func redact(_ text: String) -> String {
        var out = text
        for rule in Self.secretRules { out = rule.apply(to: out) }
        out = redactHomeFolders(out)
        for user in userNames { out = Self.replaceWord(user, with: Self.maskedUser, in: out) }
        if !options.includeHostNames {
            for (name, alias) in aliases { out = Self.replaceWord(name, with: alias, in: out) }
        }
        if options.maskIPAddresses { out = Self.maskIPs(out) }
        return out
    }

    // MARK: - Secrets

    struct Rule: Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String, options: NSRegularExpression.Options = []) {
            // The patterns are constants; a bad one is a programming error.
            regex = try! NSRegularExpression(pattern: pattern, options: options)
            self.template = template
        }

        func apply(to text: String) -> String {
            regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template
            )
        }
    }

    /// Key words that make a key or label name a secret.
    static let secretKeyWords =
        "password|passwd|passphrase|pwd|secret|token|api[_.-]?key|apikey|access[_.-]?key|private[_.-]?key"
        + "|credential|auth|cookie|signature|salt|dsn|connection[_.-]?string"

    static let secretRules: [Rule] = {
        let key = "[A-Za-z0-9_.\\-]*(?:\(secretKeyWords))[A-Za-z0-9_.\\-]*"
        return [
            Rule("-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----", "<redacted private key>"),
            // scheme://user:password@host
            Rule("([A-Za-z][A-Za-z0-9+.\\-]*://)[^/\\s:@]+:[^/\\s@]+@", "$1\(redacted)@"),
            Rule("\\b(Bearer|Basic|Token)\\s+[A-Za-z0-9._~+/=\\-]{8,}", "$1 \(redacted)", options: .caseInsensitive),
            Rule("\\bgh[pousr]_[A-Za-z0-9]{20,}", redacted),
            Rule("\\bgithub_pat_[A-Za-z0-9_]{20,}", redacted),
            Rule("\\bglpat-[A-Za-z0-9_\\-]{20,}", redacted),
            Rule("\\bdckr_pat_[A-Za-z0-9_\\-]{20,}", redacted),
            Rule("\\bnpm_[A-Za-z0-9]{30,}", redacted),
            Rule("\\bsk-[A-Za-z0-9_\\-]{16,}", redacted),
            Rule("\\bxox[abposr]-[A-Za-z0-9\\-]{10,}", redacted),
            Rule("\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b", redacted),
            Rule("\\beyJ[A-Za-z0-9_\\-]{8,}\\.[A-Za-z0-9_\\-]{8,}\\.[A-Za-z0-9_\\-]{8,}", redacted),
            // JSON: "API_TOKEN": "value"
            Rule("(\"\(key)\"\\s*:\\s*)\"(?:[^\"\\\\]|\\\\.)*\"", "$1\"\(redacted)\"", options: .caseInsensitive),
            // Env entries in a JSON list or a quoted string: "NAME=value"
            Rule("\"([A-Z_][A-Z0-9_]*)=(?:[^\"\\\\]|\\\\.)*\"", "\"$1=\(redacted)\""),
            // -e NAME=value, --env NAME=value, --env=NAME=value
            Rule("(\\s(?:-e|--env)[\\s=]+)([A-Za-z_][A-Za-z0-9_]*)=(\"[^\"]*\"|'[^']*'|\\S+)", "$1$2=\(redacted)"),
            // KEY=value, key: value, label.key=value (the key looks like a secret)
            Rule("(\(key))(\\s*[=:]\\s*)(\"[^\"]*\"|'[^']*'|[^\\s,;}\\]]+)", "$1$2\(redacted)", options: .caseInsensitive),
        ]
    }()

    // MARK: - Names

    private func redactHomeFolders(_ text: String) -> String {
        var out = Self.homeFolders.apply(to: text)
        out = Self.linuxHomeFolders.apply(to: out)
        return out
    }

    static let homeFolders = Rule("/Users/(?!Shared\\b)[^/\\s\"':]+", "~")
    static let linuxHomeFolders = Rule("/home/[^/\\s\"':]+", "/home/\(maskedUser)")

    /// Replaces `word` where it is not part of a longer name (any case).
    static func replaceWord(_ word: String, with replacement: String, in text: String) -> String {
        let pattern = "(?<![A-Za-z0-9_\\-])" + NSRegularExpression.escapedPattern(for: word) + "(?![A-Za-z0-9_\\-])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text),
            withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
        )
    }

    // MARK: - IP addresses

    static let ipv4 = try! NSRegularExpression(pattern: "(?<![0-9.])(?:[0-9]{1,3}\\.){3}[0-9]{1,3}(?![0-9.])")
    static let ipv6 = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9:.])(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?![A-Za-z0-9:])")

    static func maskIPs(_ text: String) -> String {
        var out = replaceMatches(of: ipv4, in: text) { match in
            let parts = match.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
            if parts[0] == 127 || parts == [0, 0, 0, 0] { return nil }
            return maskedIP
        }
        out = replaceMatches(of: ipv6, in: out) { match in
            // A time such as 10:42:07 has no hex letter and no `::`.
            let hasLetter = match.contains { "abcdefABCDEF".contains($0) }
            guard match.contains("::") || hasLetter else { return nil }
            if match == "::1" || match == "::" { return nil }
            return maskedIP
        }
        return out
    }

    /// Replaces each match for which `transform` gives a value.
    static func replaceMatches(of regex: NSRegularExpression, in text: String, _ transform: (String) -> String?) -> String {
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let found = ns.substring(with: match.range)
            guard let replacement = transform(found) else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += replacement
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
