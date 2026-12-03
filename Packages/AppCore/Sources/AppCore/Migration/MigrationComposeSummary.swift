import Foundation
import DockerKit

/// A Compose project on the source host, for step 3.
public struct MigrationComposeProject: Identifiable, Hashable, Sendable {
    public var name: String
    public var services: [String]
    public var workingDirectory: String?
    public var configFiles: [String]
    /// The first Compose file that exists on this Mac, or nil.
    public var localFile: String?

    public var id: String { name }
}

/// Groups the containers of a host by their Compose project.
public enum MigrationComposeSummary {
    /// `fileExists` is nil for a remote host: its files are not on this Mac.
    public static func projects(
        in containers: [ContainerSummary], fileExists: ((String) -> Bool)?
    ) -> [MigrationComposeProject] {
        var order: [String] = []
        var byName: [String: MigrationComposeProject] = [:]
        for container in containers {
            guard let name = container.composeProject, !name.isEmpty else { continue }
            var project = byName[name] ?? MigrationComposeProject(
                name: name, services: [], workingDirectory: nil, configFiles: [], localFile: nil
            )
            if byName[name] == nil { order.append(name) }
            if let service = container.labels[ComposeRunner.Label.service], !project.services.contains(service) {
                project.services.append(service)
            }
            if project.workingDirectory == nil {
                project.workingDirectory = container.labels[ComposeRunner.Label.workingDir].flatMap { $0.isEmpty ? nil : $0 }
            }
            if project.configFiles.isEmpty {
                project.configFiles = configFiles(container.labels[ComposeRunner.Label.configFiles])
            }
            byName[name] = project
        }
        return order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { name in
            guard var project = byName[name] else { return nil }
            project.services.sort()
            if let fileExists { project.localFile = project.configFiles.first(where: fileExists) }
            return project
        }
    }

    /// The label holds the files separated by commas.
    static func configFiles(_ label: String?) -> [String] {
        (label ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
