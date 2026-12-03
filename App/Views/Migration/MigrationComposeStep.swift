import SwiftUI
import AppCore

/// Step 3: the Compose projects of the source and how to run them in Gantry.
struct MigrationComposeStep: View {
    let sourceID: UUID?
    /// Closes the assistant, so the Compose Up sheet can open.
    let close: () -> Void

    @Environment(AppModel.self) private var model

    private var source: HostSession? {
        model.sessions.first { $0.id == sourceID && !$0.host.isAppleContainer }
            ?? model.sessions.first { !$0.host.isAppleContainer }
    }

    var body: some View {
        if let source {
            projects(of: source)
        } else {
            ContentUnavailableView(
                "No Docker Host", systemImage: "shippingbox",
                description: Text("Add a Docker host in step 1 first.")
            )
        }
    }

    private func projects(of source: HostSession) -> some View {
        let local = source.host.isLocal
        let projects = MigrationComposeSummary.projects(
            in: source.containers, fileExists: local ? { FileManager.default.fileExists(atPath: $0) } : nil
        )
        return List {
            Text("To run a project on the Apple host, choose Docker > Open Compose File…, select the Compose file, then select the Apple host.")
                .foregroundStyle(.secondary)
            if projects.isEmpty {
                Text("\(source.host.name) has no Compose projects.")
            }
            ForEach(projects) { project in
                MigrationComposeRow(project: project, hostName: source.host.name, open: open)
            }
        }
        .task(id: source.id) { await source.refreshContainers() }
    }

    private func open(_ file: String) {
        close()
        // After the sheet closes: ContentView shows one sheet at a time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NotificationCenter.default.post(name: .gantryOpenComposeFile, object: URL(fileURLWithPath: file))
        }
    }
}

/// One project: its services, folder and files.
private struct MigrationComposeRow: View {
    let project: MigrationComposeProject
    let hostName: String
    let open: (String) -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).font(.headline)
                Text("Services: \(project.services.joined(separator: ", "))")
                    .font(.callout)
                ForEach(project.configFiles, id: \.self) { file in
                    Text(file).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if project.localFile == nil, !project.configFiles.isEmpty {
                    Text("The Compose file is on \(hostName). Copy it to this Mac first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let file = project.localFile {
                Button("Open…") { open(file) }
            }
        }
        .padding(.vertical, 2)
    }
}
