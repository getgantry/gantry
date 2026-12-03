import SwiftUI
import AppCore

/// Step 1: the Docker tools that Gantry found, and their contexts as hosts.
struct MigrationHostsStep: View {
    let scan: MigrationScan
    @Binding var sourceID: UUID?

    @Environment(AppModel.self) private var model
    @State private var selected: Set<String> = []
    @State private var defaultSocket: String? = MigrationHostPlan.liveDefaultLocalSocket()
    @State private var addedCount: Int?

    var body: some View {
        if scan.isEmpty {
            ContentUnavailableView(
                "No Docker Tools Found",
                systemImage: "magnifyingglass",
                description: Text("Gantry looked for Docker Desktop, OrbStack, Colima and Rancher Desktop. To connect to another engine, use Add Host in the sidebar.")
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                list
                Divider()
                addBar
            }
            .onAppear { selected = Set(scan.allCandidates.filter { state(of: $0).isNew }.map(\.id)) }
        }
    }

    private var list: some View {
        List {
            ForEach(scan.tools) { tool in
                Section {
                    MigrationEvidenceRows(evidence: tool.evidence)
                    ForEach(tool.candidates) { candidateRow($0) }
                } header: {
                    MigrationToolHeader(tool: tool)
                }
            }
            if !scan.otherCandidates.isEmpty {
                Section("Other Docker Contexts") {
                    ForEach(scan.otherCandidates) { candidateRow($0) }
                }
            }
        }
    }

    private func state(of candidate: HostCandidate) -> HostCandidateState {
        MigrationHostPlan.state(of: candidate, existing: model.sessions.map(\.host), defaultLocalSocket: defaultSocket)
    }

    private func candidateRow(_ candidate: HostCandidate) -> some View {
        MigrationCandidateRow(candidate: candidate, state: state(of: candidate), isOn: binding(for: candidate.id))
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { on in if on { selected.insert(id) } else { selected.remove(id) } }
        )
    }

    private var toAdd: [DockerHost] {
        let chosen = scan.allCandidates.filter { selected.contains($0.id) }
        return MigrationHostPlan.hostsToAdd(chosen, existing: model.sessions.map(\.host), defaultLocalSocket: defaultSocket)
    }

    private var addBar: some View {
        HStack {
            if let addedCount {
                Text("Added \(addedCount) hosts.").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Add Hosts") { addHosts() }
                .disabled(toAdd.isEmpty)
        }
        .padding(12)
    }

    private func addHosts() {
        let hosts = toAdd
        // The sidebar row of each new host connects it.
        for host in hosts { model.addHost(host) }
        addedCount = hosts.count
        if sourceID == nil { sourceID = hosts.first?.id }
    }
}

/// The name of a tool and whether its engine runs.
private struct MigrationToolHeader: View {
    let tool: DetectedTool

    var body: some View {
        HStack {
            Text(tool.tool.displayName)
            Spacer()
            Label(
                tool.isRunning ? String(localized: "Socket found") : String(localized: "Not running"),
                systemImage: tool.isRunning ? "checkmark.circle" : "moon.zzz"
            )
            .font(.caption)
        }
    }
}

/// What Gantry found for one tool.
private struct MigrationEvidenceRows: View {
    let evidence: [MigrationEvidence]

    var body: some View {
        ForEach(evidence, id: \.self) { item in
            Label(text(item), systemImage: symbol(item))
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func text(_ item: MigrationEvidence) -> String {
        switch item {
        case .app(let path): String(localized: "App: \(short(path))")
        case .program(let path): String(localized: "Program: \(short(path))")
        case .socket(let path): String(localized: "Socket: \(short(path))")
        case .context(let name): String(localized: "Docker context: \(name)")
        }
    }

    private func symbol(_ item: MigrationEvidence) -> String {
        switch item {
        case .app: "macwindow"
        case .program: "terminal"
        case .socket: "powerplug"
        case .context: "doc.text"
        }
    }
}

/// One host that step 1 can add.
private struct MigrationCandidateRow: View {
    let candidate: HostCandidate
    let state: HostCandidateState
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(!state.isNew)
    }

    private var endpoint: String {
        switch candidate.endpoint {
        case .socket(let path): short(path)
        case .ssh(let ssh): "ssh://" + (ssh.username.isEmpty ? "" : ssh.username + "@") + ssh.host + ":\(ssh.port)"
        case .unsupported(let text): text
        }
    }

    private var detail: String {
        switch state {
        case .new: endpoint
        case .alreadyAdded(let name): String(localized: "Already added as \(name)")
        case .unsupported(let reason): reason
        }
    }
}

/// A path with `~` for the home folder.
private func short(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
