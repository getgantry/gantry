import SwiftUI
import AppCore
import DockerKit

/// The detail of one model: its values, the endpoint URLs and a prompt test.
struct ModelDetailView: View {
    let session: HostSession
    let model: ModelRunnerModel
    let remove: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                ModelInfoGrid(model: model)
                if let endpoints = session.modelRunnerEndpoints {
                    ModelEndpointBox(endpoints: endpoints)
                }
                ModelPromptPanel(session: session, model: model)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(model.displayName)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer()
            Button(role: .destructive, action: remove) {
                Label("Remove…", systemImage: "trash")
            }
            .help("Remove this model from the host")
        }
    }
}

/// The values that DMR reads from the model file.
private struct ModelInfoGrid: View {
    let model: ModelRunnerModel

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            row("Architecture", model.config?.architecture)
            row("Parameters", model.config?.parameters)
            row("Quantization", model.config?.quantization)
            row("Format", model.config?.format?.uppercased())
            row("Size", model.config?.size)
            row("Context", model.config?.contextSize.map { $0.formatted() })
            row("Created", model.created.map { $0.formatted(date: .abbreviated, time: .omitted) })
            GridRow {
                Text("ID").foregroundStyle(.secondary)
                Text(verbatim: model.id).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            ModelValueText(value: value)
        }
    }
}

/// The OpenAI-compatible base URLs, each with a Copy button.
struct ModelEndpointBox: View {
    let endpoints: ModelRunnerEndpoints

    var body: some View {
        GroupBox("OpenAI-Compatible Endpoint") {
            VStack(alignment: .leading, spacing: 8) {
                EndpointRow(title: "On the host", url: endpoints.host)
                EndpointRow(title: "From containers", url: endpoints.containers)
                if endpoints.needsDesktopTCP {
                    Text("Programs on the host can use this URL when host-side TCP support is on in the Docker Desktop settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}

private struct EndpointRow: View {
    let title: LocalizedStringKey
    let url: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: url).font(.callout.monospaced()).textSelection(.enabled)
            }
            Spacer()
            Button {
                copyToPasteboard(url)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Copy the URL")
            .accessibilityLabel(Text("Copy \(url)"))
        }
    }
}

/// Sends one short prompt to the model and shows the answer.
private struct ModelPromptPanel: View {
    let session: HostSession
    let model: ModelRunnerModel

    @State private var prompt = ""
    @State private var running = false
    @State private var answer: ModelChatResult?
    @State private var elapsed: Duration?
    @State private var error: String?

    var body: some View {
        GroupBox("Test Prompt") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Type a short prompt", text: $prompt, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(run)
                HStack {
                    Button("Run", action: run)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(running || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if running { ProgressView().controlSize(.small) }
                }
                result
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    @ViewBuilder
    private var result: some View {
        if let error {
            InlineErrorText(message: error)
        } else if let answer {
            ModelAnswerView(answer: answer, elapsed: elapsed)
        }
    }

    private func run() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running else { return }
        running = true
        error = nil
        let clock = ContinuousClock()
        let start = clock.now
        Task {
            defer { running = false }
            do {
                answer = try await session.runModelPrompt(model: model.reference, prompt: text)
                elapsed = clock.now - start
            } catch {
                answer = nil
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ModelAnswerView: View {
    let answer: ModelChatResult
    let elapsed: Duration?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(answer.text.isEmpty ? String(localized: "The model returned no text.") : answer.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            if let elapsed {
                Text(footer(elapsed))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func footer(_ elapsed: Duration) -> String {
        elapsed.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated, maximumUnitCount: 1))
    }
}
