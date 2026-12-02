import SwiftUI
import AppCore
import DockerKit

/// The Checkpoints tab (experimental, Docker with CRIU): the saved states of
/// a container, with create, restore and delete. Shown only when
/// `HostSession.checkpointSupport` is `.supported`.
struct ContainerCheckpointsView: View {
    let session: HostSession
    let container: ContainerSummary

    @State private var checkpoints: [ContainerCheckpoint] = []
    @State private var isLoading = true
    @State private var failure: CheckpointFailure?
    @State private var showCreate = false
    @State private var busyName: String?
    @State private var pendingDelete: DestructiveAction?

    /// The container from the live list, so that the state follows a stop.
    private var current: ContainerSummary {
        session.containers.first { $0.id == container.id } ?? container
    }

    private var isRunning: Bool { current.state.isRunning }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let failure {
                CheckpointFailureView(failure: failure).padding()
            }
            content
        }
        .task(id: container.id) { await load() }
        .sheet(isPresented: $showCreate) {
            CreateCheckpointSheet(session: session, container: current, existing: checkpoints) {
                Task { await load() }
            }
        }
        .destructiveConfirmation($pendingDelete) { action, _ in await delete(action) }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("Checkpoints").font(.headline)
            ExperimentalBadge()
            Spacer(minLength: 8)
            Button("Create Checkpoint…", systemImage: "camera.badge.clock") { showCreate = true }
                .disabled(!isRunning)
                .help(isRunning ? Text("Save the state of the running container.") : Text("Only a running container can be saved to a checkpoint."))
            Button {
                Task { await load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh")
            .accessibilityLabel("Refresh")
        }
        .padding(8)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading && checkpoints.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if checkpoints.isEmpty {
            ContentUnavailableView(
                "No Checkpoints",
                systemImage: "camera.badge.clock",
                description: Text("A checkpoint saves the memory and processes of a running container with CRIU. Restore starts the stopped container from that state.")
            )
        } else {
            List(checkpoints) { checkpoint in
                CheckpointRow(
                    checkpoint: checkpoint,
                    canRestore: !isRunning,
                    isBusy: busyName == checkpoint.name,
                    restore: { Task { await restore(checkpoint) } },
                    delete: { pendingDelete = .deleteCheckpoint(checkpoint.name, containerID: container.id) }
                )
            }
        }
    }

    // MARK: - Actions

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            checkpoints = try await session.checkpoints(containerID: container.id)
            failure = nil
        } catch {
            failure = CheckpointFailure(error)
        }
    }

    private func restore(_ checkpoint: ContainerCheckpoint) async {
        busyName = checkpoint.name
        defer { busyName = nil }
        do {
            try await session.restoreCheckpoint(containerID: container.id, name: checkpoint.name)
            failure = nil
        } catch {
            failure = CheckpointFailure(error)
        }
    }

    private func delete(_ action: DestructiveAction) async {
        guard let name = action.targets.last else { return }
        do {
            try await session.deleteCheckpoint(containerID: container.id, name: name)
            failure = nil
        } catch {
            failure = CheckpointFailure(error)
        }
        await load()
    }
}

// MARK: - Pieces

/// A daemon error with the explanation of its kind.
struct CheckpointFailure: Equatable {
    var explanation: String?
    var message: String

    init(_ error: Error) {
        explanation = ContainerCheckpoints.failure(for: error).explanation
        message = ContainerCheckpoints.daemonMessage(of: error)
    }
}

struct CheckpointFailureView: View {
    let failure: CheckpointFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(failure.explanation ?? failure.message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout)
            if failure.explanation != nil {
                Text(failure.message)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The "Experimental" text badge: a word, not a color only.
struct ExperimentalBadge: View {
    var body: some View {
        Text("Experimental")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(.orange)
            .background(.orange.opacity(0.15), in: Capsule())
            .help("Docker marks container checkpoints as experimental. They need a daemon in experimental mode and CRIU on the host.")
    }
}

private struct CheckpointRow: View {
    let checkpoint: ContainerCheckpoint
    let canRestore: Bool
    let isBusy: Bool
    let restore: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(checkpoint.name).textSelection(.enabled)
            Spacer(minLength: 8)
            if isBusy { ProgressView().controlSize(.small) }
            Button("Restore", action: restore)
                .disabled(!canRestore || isBusy)
                .help(canRestore ? Text("Start the container from this checkpoint.") : Text("Stop the container to restore a checkpoint."))
            Button(role: .destructive, action: delete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .help("Delete")
            .accessibilityLabel("Delete")
        }
        .padding(.vertical, 2)
    }
}
