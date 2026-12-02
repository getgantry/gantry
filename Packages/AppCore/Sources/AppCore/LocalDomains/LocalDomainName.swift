import Foundation

/// Host names of the local domains feature: `<container>.gantry.localhost` and
/// `<service>-<project>.gantry.localhost`. Names under `.localhost` resolve to
/// the Mac itself, so no DNS setup is necessary. Each name has one label
/// below the zone, so one wildcard certificate covers all names.
public enum LocalDomainName {
    /// The zone below which every local domain lives.
    public static let zone = "gantry.localhost"

    /// A valid DNS label made from a raw name: lower case `a-z`, `0-9` and
    /// `-`, at most 63 characters, no `-` at the ends. Other characters become
    /// `-`, and runs of `-` collapse. Nil when nothing usable remains.
    public static func label(_ raw: String) -> String? {
        var out = ""
        var lastDash = false
        for scalar in raw.lowercased().unicodeScalars {
            let ok = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
            if ok {
                out.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        var label = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if label.count > 63 {
            label = String(label.prefix(63)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        return label.isEmpty ? nil : label
    }

    /// `<container>.gantry.localhost`, or nil for a name with no usable label.
    public static func containerHost(_ name: String) -> String? {
        label(name).map { "\($0).\(zone)" }
    }

    /// `<service>-<project>.gantry.localhost` for a Compose container. The
    /// label is cut to 63 characters.
    public static func serviceHost(service: String, project: String) -> String? {
        guard let service = label(service), let project = label(project),
              let joined = label("\(service)-\(project)") else { return nil }
        return "\(joined).\(zone)"
    }

    /// The host name of a `Host` header value, in lower case, without the
    /// port and without a final dot. Nil for an empty value.
    public static func normalizeHostHeader(_ value: String) -> String? {
        var host = value.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("[") {
            // IPv6 literal: "[::1]:80" → "::1".
            guard let end = host.firstIndex(of: "]") else { return nil }
            host = String(host[host.index(after: host.startIndex)..<end])
        } else if let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    /// The URL of a local domain. The port is left out when it is the default
    /// port of the scheme.
    public static func url(host: String, https: Bool, port: Int) -> URL? {
        let scheme = https ? "https" : "http"
        let isDefault = (https && port == 443) || (!https && port == 80)
        return URL(string: isDefault ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)")
    }
}
