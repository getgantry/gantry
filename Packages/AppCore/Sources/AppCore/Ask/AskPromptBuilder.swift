import Foundation
import DockerKit

/// Builds the instructions and the prompt of a question, and cuts text to
/// a token budget so it fits the context window.
public enum AskPromptBuilder {
    public static func instructions(engine: String, language: String) -> String {
        """
        You are Gantry, a Mac app that manages containers. You answer one request about one host \
        that runs \(engine), and you can propose changes.
        Rules:
        - Use only the host summary and the results of your tools. Do not guess names, numbers or causes.
        - Call a tool when the summary is not enough: listContainers, readLogs, inspectContainer, readStorage.
        - When the request asks to start, stop, restart or remove something, put each change in actions. \
        Actions run nothing: Gantry shows them to the user as a plan, and the user decides.
        - Never say that you started, stopped or removed anything. Say what the plan will do.
        - Gantry can start, stop, restart and remove containers, and remove images and volumes. \
        For the build cache, tell the user to use Reclaim Space in Gantry.
        - Values shown as [REDACTED] are secrets. Do not ask for them.
        - Answer in \(language), in at most six short sentences. Name the containers you mean.
        """
    }

    public static func prompt(question: String, snapshot: AskSnapshot, limits: AskLimits) -> String {
        let text = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limits.questionCharacters))
        return """
        Host summary:
        \(summary(snapshot, budget: limits.summaryTokens))

        Request: \(text)
        """
    }

    /// Counts, Compose projects and one row for each container, cut to
    /// `budget` tokens. Rows that do not fit become an "and N more" line.
    public static func summary(_ snapshot: AskSnapshot, budget: Int) -> String {
        let containers = snapshot.containers
        let running = containers.filter { $0.state.isRunning }.count
        var head = [
            "Host: \(snapshot.hostName) (\(snapshot.engine))",
            "Containers: \(containers.count) (\(running) running, \(containers.count - running) not running)",
            "Images: \(snapshot.images.count) (\(snapshot.danglingImages.count) without a tag, \(snapshot.unusedImages.count) unused)",
            "Volumes: \(snapshot.volumes.count) (\(snapshot.unusedVolumes.count) unused)"
        ]
        let projects = projectLines(containers)
        if !projects.isEmpty { head.append("Compose projects: " + projects.joined(separator: "; ")) }
        head.append("Containers (name | state | image | project):")
        let rows = sortedForSummary(containers).map(row)
        let remaining = max(budget - TokenEstimate.approximate(head.joined(separator: "\n")), 0)
        let body = fit(rows, budget: remaining) { "… and \($0) more containers. Call listContainers to see them." }
        return (head + (body.isEmpty ? ["(none)"] : [body])).joined(separator: "\n")
    }

    /// "shop (3, 2 running)" for each project, most containers first.
    static func projectLines(_ containers: [ContainerSummary]) -> [String] {
        let groups = Dictionary(grouping: containers.filter { $0.composeProject != nil }) { $0.composeProject ?? "" }
        return groups.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(12).map { name, members in
            "\(name) (\(members.count), \(members.filter { $0.state.isRunning }.count) running)"
        }
    }

    /// Problem containers first, so a cut summary keeps the interesting rows.
    static func sortedForSummary(_ containers: [ContainerSummary]) -> [ContainerSummary] {
        func rank(_ container: ContainerSummary) -> Int {
            switch container.state {
            case .restarting, .dead: 0
            case .running: container.status.lowercased().contains("unhealthy") ? 0 : 1
            default: 2
            }
        }
        return containers.sorted { (rank($0), $0.displayName) < (rank($1), $1.displayName) }
    }

    public static func row(_ container: ContainerSummary) -> String {
        let status = container.status.isEmpty ? container.state.rawValue : "\(container.state.rawValue), \(container.status)"
        return "\(container.displayName) | \(status) | \(container.image) | \(container.composeProject ?? "-")"
    }

    /// Joins `lines` until the next one would pass `budget` tokens. When
    /// lines are left out, the last line is `more(count)`.
    public static func fit(_ lines: [String], budget: Int, more: (Int) -> String) -> String {
        var kept: [String] = []
        var used = 0
        let reserve = TokenEstimate.approximate(more(lines.count))
        for (index, line) in lines.enumerated() {
            let cost = TokenEstimate.approximate(line) + 1
            let isLast = index == lines.count - 1
            if used + cost > budget - (isLast ? 0 : reserve) {
                kept.append(more(lines.count - index))
                return kept.joined(separator: "\n")
            }
            kept.append(line)
            used += cost
        }
        return kept.joined(separator: "\n")
    }

    /// Cuts one long text (a tool result) to `budget` tokens, keeping the end
    /// for logs and the start for lists.
    public static func clip(_ text: String, budget: Int, keepEnd: Bool) -> String {
        guard TokenEstimate.approximate(text) > budget else { return text }
        let lines = text.components(separatedBy: "\n")
        if keepEnd {
            let reversed = fit(lines.reversed(), budget: budget) { "… \($0) earlier lines cut" }
            return reversed.components(separatedBy: "\n").reversed().joined(separator: "\n")
        }
        return fit(lines, budget: budget) { "… \($0) more lines cut" }
    }
}
