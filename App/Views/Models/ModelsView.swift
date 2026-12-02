import SwiftUI
import AppCore
import DockerKit

/// The Models section (spec 030): the local models of Docker Model Runner on
/// a Docker host, with pull, remove, a prompt test and the endpoint URLs.
struct ModelsView: View {
    let session: HostSession
    @Binding var selection: String?

    @State private var showingPull = false
    @State private var removal: DestructiveAction?
    @State private var loading = false

    private var selected: ModelRunnerModel? {
        session.models.first { $0.id == selection }
    }

    var body: some View {
        HSplitView {
            ModelListPane(session: session, selection: $selection) { showingPull = true }
                .frame(minWidth: 420, idealWidth: 600, maxWidth: .infinity)
            detail
                .frame(minWidth: 340, idealWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Models")
        .toolbar { toolbarItems }
        .task(id: session.id) { await refresh() }
        .onSectionCommand(.refresh, .models) { Task { await refresh() } }
        .onSectionCommand(.newItem, .models) { showingPull = true }
        .sheet(isPresented: $showingPull) { PullModelSheet(session: session) }
        .destructiveConfirmation($removal) { action, force in
            await remove(action, force: force)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let selected {
            ModelDetailView(session: session, model: selected) { removal = .removeModel(selected) }
                .id(selected.id)
        } else {
            ModelEndpointPlaceholder(endpoints: session.modelRunnerEndpoints)
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem {
            Button {
                showingPull = true
            } label: {
                Label("Pull Model…", systemImage: "arrow.down.circle")
            }
            .help("Pull a model from Docker Hub or Hugging Face")
        }
        ToolbarItem {
            Button {
                if let selected { removal = .removeModel(selected) }
            } label: {
                Label("Remove Model", systemImage: "trash")
            }
            .help("Remove the selected model from this host")
            .disabled(selected == nil)
        }
        ToolbarItem {
            Button {
                Task { await refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Refresh")
            .disabled(loading)
        }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        await session.refreshModels()
    }

    private func remove(_ action: DestructiveAction, force: Bool) async {
        guard let reference = action.targets.first else { return }
        do {
            try await session.removeModel(reference: reference, force: force)
        } catch {
            session.lastError = String(localized: "Could not remove the model: \(error.localizedDescription)")
        }
    }
}

/// The table of models, with the empty and error states.
private struct ModelListPane: View {
    let session: HostSession
    @Binding var selection: ModelRunnerModel.ID?
    let pull: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let error = session.modelListError {
                Label(String(localized: "Could not load the models: \(error)"), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            ModelTable(models: session.models, selection: $selection)
                .overlay {
                    if session.models.isEmpty { emptyState }
                }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Models", systemImage: "brain")
        } description: {
            Text("Pull a model to run it with Docker Model Runner on this host.")
        } actions: {
            Button("Pull Model…", action: pull)
        }
    }
}

/// Name, parameters, quantization, format and size of each model.
private struct ModelTable: View {
    let models: [ModelRunnerModel]
    @Binding var selection: ModelRunnerModel.ID?

    var body: some View {
        Table(models, selection: $selection) {
            TableColumn("Name") { model in
                Text(model.displayName).lineLimit(1).truncationMode(.middle)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Parameters") { model in ModelValueText(value: model.config?.parameters) }
                .width(min: 60, ideal: 80)
            TableColumn("Quantization") { model in ModelValueText(value: model.config?.quantization) }
                .width(min: 70, ideal: 90)
            TableColumn("Format") { model in ModelValueText(value: model.config?.format?.uppercased()) }
                .width(min: 50, ideal: 60)
            TableColumn("Size") { model in ModelValueText(value: model.config?.size) }
                .width(min: 70, ideal: 90)
        }
    }
}

/// A DMR value, or a dash when DMR does not give it.
struct ModelValueText: View {
    let value: String?

    var body: some View {
        if let value, !value.isEmpty {
            Text(value).monospacedDigit()
        } else {
            Text(verbatim: "—")
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Unknown"))
        }
    }
}

/// The detail column without a selection: the endpoint URLs.
private struct ModelEndpointPlaceholder: View {
    let endpoints: ModelRunnerEndpoints?

    var body: some View {
        VStack(spacing: 20) {
            ContentUnavailableView("No Model Selected", systemImage: "brain",
                                   description: Text("Select a model to see its details and to test it."))
            if let endpoints {
                ModelEndpointBox(endpoints: endpoints)
                    .padding(.horizontal)
            }
        }
        .padding(.bottom)
    }
}
