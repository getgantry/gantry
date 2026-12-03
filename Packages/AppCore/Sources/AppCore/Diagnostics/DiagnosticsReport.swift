import Foundation

/// One file of a diagnostics report, as the preview shows it and the zip holds it.
public struct DiagnosticsFile: Identifiable, Sendable, Equatable {
    public var name: String
    public var text: String
    public var id: String { name }

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

/// The redacted files of a report and its short summary. It is made again
/// from the same snapshot when the user changes an option, so the preview
/// changes at once.
public struct DiagnosticsReport: Sendable, Equatable {
    public static let issuesURL = "https://github.com/getgantry/gantry/issues/new"
    public static let summaryLineLimit = 40
    public static let issueURLLimit = 7000
    public static let operationLimit = 20

    public var files: [DiagnosticsFile]
    public var summary: String
    public var createdAt: Date

    public init(snapshot: DiagnosticsSnapshot, options: DiagnosticsRedactionOptions) {
        let redactor = Self.redactor(for: snapshot, options: options)
        let summary = redactor.redact(Self.summaryText(snapshot))
        var files = [DiagnosticsFile(name: "summary.md", text: summary)]
        for (index, host) in snapshot.hosts.enumerated() {
            files.append(DiagnosticsFile(
                name: "hosts/\(DiagnosticsRedactor.alias(index)).txt",
                text: redactor.redact(Self.hostText(host))
            ))
        }
        files.append(DiagnosticsFile(name: "gantry-log.txt", text: redactor.redact(Self.logText(snapshot))))
        files.append(DiagnosticsFile(name: "activity.txt", text: redactor.redact(Self.activityText(snapshot))))
        self.files = files
        self.summary = summary
        self.createdAt = snapshot.createdAt
    }

    public static func redactor(for snapshot: DiagnosticsSnapshot, options: DiagnosticsRedactionOptions) -> DiagnosticsRedactor {
        DiagnosticsRedactor(
            options: options,
            hostNames: snapshot.hosts.map { [$0.name] + [$0.sshHost].compactMap { $0 } + $0.otherNames },
            computerNames: snapshot.system.computerNames,
            userNames: [snapshot.system.userName] + snapshot.hosts.compactMap(\.sshUser)
        )
    }

    // MARK: - Output

    /// `Gantry-Diagnostics-2026-12-02-1405.zip`
    public var fileName: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmm"
        return "Gantry-Diagnostics-\(format.string(from: createdAt)).zip"
    }

    public func zipData() -> Data {
        let folder = (fileName as NSString).deletingPathExtension
        return StoredZip.archive(
            files.map { StoredZip.Entry(path: "\(folder)/\($0.name)", data: Data($0.text.utf8)) },
            date: createdAt
        )
    }

    /// The new-issue page with the summary in the body. Nothing is uploaded:
    /// the user attaches the zip by hand.
    public func issueURL() -> URL {
        var lines = summary.components(separatedBy: "\n")
        while true {
            let body = """
            ## What happened

            <!-- What did you do, and what did you expect? -->

            ## Diagnostics

            \(lines.joined(separator: "\n"))

            _Made with Help > Create Diagnostics Report. Attach the zip file to give the full report._
            """
            var components = URLComponents(string: Self.issuesURL)!
            components.queryItems = [URLQueryItem(name: "body", value: body)]
            let url = components.url!
            if url.absoluteString.count <= Self.issueURLLimit || lines.count <= 1 { return url }
            lines.removeLast()
        }
    }

    // MARK: - Texts

    static func stamp(_ date: Date) -> String { date.formatted(.iso8601) }

    static func summaryText(_ snapshot: DiagnosticsSnapshot) -> String {
        var lines = [
            "### Gantry diagnostics",
            "",
            "- Gantry: \(snapshot.app.version) (\(snapshot.app.build))",
            "- macOS: \(snapshot.system.macOS)",
            "- Mac: \(snapshot.system.hardwareModel) (\(snapshot.system.architecture))",
            "- Created: \(stamp(snapshot.createdAt))",
            "",
            "#### Hosts",
        ]
        if snapshot.hosts.isEmpty { lines.append("- No hosts") }
        for host in snapshot.hosts {
            lines.append("- \(host.name) (\(host.kind.rawValue)): \(host.reachability.rawValue), \(oneLine(host.status))")
        }
        let failures = recentOperations(snapshot).filter(\.isFailure)
        if !failures.isEmpty {
            lines += ["", "#### Failed operations"]
            for operation in failures {
                let host = operation.hostName.map { " on \($0)" } ?? ""
                lines.append("- \(operation.kind)\(host): \(oneLine(operation.title)): \(oneLine(operation.error ?? "failed"))")
            }
        }
        if lines.count > summaryLineLimit {
            lines = Array(lines.prefix(summaryLineLimit - 1)) + ["- …"]
        }
        return lines.joined(separator: "\n")
    }

    static func hostText(_ host: DiagnosticsSnapshot.Host) -> String {
        var lines = [
            "Host: \(host.name)",
            "Kind: \(host.kind.rawValue)",
            "Reachable: \(host.reachability.rawValue)",
            "Status: \(host.status)",
        ]
        for section in host.sections {
            lines += ["", "## \(section.title)", section.body.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func logText(_ snapshot: DiagnosticsSnapshot) -> String {
        var lines = ["Gantry log entries of the last hour (all Gantry processes)", ""]
        if let problem = snapshot.logProblem {
            lines.append("The log could not be read: \(problem)")
        } else if snapshot.logEntries.isEmpty {
            lines.append("No entries.")
        }
        for entry in snapshot.logEntries {
            let process = entry.processID.map { " pid \($0)" } ?? ""
            lines.append("\(stamp(entry.date))\(process) [\(entry.level)] \(entry.category): \(entry.message)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func activityText(_ snapshot: DiagnosticsSnapshot) -> String {
        let operations = recentOperations(snapshot)
        var lines = ["The newest \(operationLimit) finished operations of Activity", ""]
        if operations.isEmpty { lines.append("No finished operations.") }
        for operation in operations {
            let end = operation.finishedAt.map(stamp) ?? "-"
            let host = operation.hostName ?? "-"
            lines.append("\(end)  \(operation.state)  \(operation.kind)  \(host)  \(operation.title)")
            if let error = operation.error { lines.append("    error: \(oneLine(error))") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func recentOperations(_ snapshot: DiagnosticsSnapshot) -> [DiagnosticsSnapshot.Operation] {
        Array(
            snapshot.operations
                .sorted { ($0.finishedAt ?? $0.startedAt) > ($1.finishedAt ?? $1.startedAt) }
                .prefix(operationLimit)
        )
    }

    static func oneLine(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > 200 ? String(flat.prefix(199)) + "…" : flat
    }
}
