import SwiftUI
import AppCore
import DockerKit

/// Saves a running container to a checkpoint (`docker checkpoint create`).
struct CreateCheckpointSheet: View {
    let session: HostSession
    let container: ContainerSummary
    let existing: [ContainerCheckpoint]
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var leaveRunning = false
    @State private var isWorking = false
    @State private var failure: CheckpointFailure?

    private var problem: ContainerCheckpoints.NameProblem? {
        ContainerCheckpoints.nameProblem(name, existing: existing)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Create Checkpoint").font(.title2.weight(.semibold))
                ExperimentalBadge()
                Spacer()
            }
            .padding()
            Divider()
            form
            Divider()
            buttons
        }
        .frame(width: 480)
        .onAppear { name = ContainerCheckpoints.defaultName(at: .now, existing: existing) }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                if let problem, !name.isEmpty {
                    Text(problem.message).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Save the memory and processes of \(container.displayName).")
            }
            Section {
                Toggle("Leave running", isOn: $leaveRunning)
            } footer: {
                Text("When this is off, the container stops after the checkpoint, the same as the Docker CLI.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let failure {
                CheckpointFailureView(failure: failure)
            }
        }
        .formStyle(.grouped)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                Task { await create() }
            } label: {
                if isWorking { ProgressView().controlSize(.small) } else { Text("Create") }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(problem != nil || isWorking)
        }
        .padding()
    }

    private func create() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await session.createCheckpoint(containerID: container.id, name: name, leaveRunning: leaveRunning)
            onCreated()
            dismiss()
        } catch {
            failure = CheckpointFailure(error)
        }
    }
}
