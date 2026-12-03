import SwiftUI
import AppKit
import AppCore
import UniformTypeIdentifiers

extension Notification.Name {
    /// Help > Create Diagnostics Report…: the main window shows the sheet.
    static let gantryShowDiagnostics = Notification.Name("gantryShowDiagnostics")
}

/// Help menu items of the diagnostics report.
struct DiagnosticsCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .help) {
            Button("Create Diagnostics Report…") {
                MainWindowActivation.activate()
                NotificationCenter.default.post(name: .gantryShowDiagnostics, object: nil)
            }
        }
    }
}

/// Collects a diagnostics report, shows every file of it, and saves it as a
/// zip only when the user clicks Save. Nothing is uploaded.
struct DiagnosticsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var snapshot: DiagnosticsSnapshot?
    @State private var options: DiagnosticsRedactionOptions
    @State private var selection: String? = "summary.md"
    @State private var copied = false
    @State private var saveError: String?

    /// Made again from the same snapshot when an option changes.
    @State private var report: DiagnosticsReport?

    /// A snapshot given here skips the collection (Debug link pictures).
    init(snapshot: DiagnosticsSnapshot? = nil, options: DiagnosticsRedactionOptions = .init()) {
        _snapshot = State(initialValue: snapshot)
        _options = State(initialValue: options)
        _report = State(initialValue: snapshot.map { DiagnosticsReport(snapshot: $0, options: options) })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 520, idealHeight: 600)
        .task {
            guard snapshot == nil else { return }
            let collected = await DiagnosticsCollector.collect(model: model)
            snapshot = collected
            report = DiagnosticsReport(snapshot: collected, options: options)
        }
        .onChange(of: options) {
            report = snapshot.map { DiagnosticsReport(snapshot: $0, options: options) }
            copied = false
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Diagnostics Report")
                .font(.headline)
            Text("Read the report before you save it. Gantry removes secrets and masks names, but you are the last check. Gantry uploads nothing.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    @ViewBuilder
    private var content: some View {
        if let report {
            DiagnosticsFilesView(report: report, selection: $selection)
        } else {
            ProgressView("Collecting diagnostics…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 20) {
                Toggle("Include host names", isOn: $options.includeHostNames)
                Toggle("Mask IP addresses", isOn: $options.maskIPAddresses)
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            DiagnosticsButtons(
                isReady: report != nil, copied: copied,
                copy: copySummary, reportIssue: reportIssue, save: save, cancel: { dismiss() }
            )
        }
        .padding()
    }

    private func copySummary() {
        guard let report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.summary, forType: .string)
        copied = true
    }

    private func reportIssue() {
        guard let report else { return }
        openURL(report.issueURL())
    }

    private func save() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = report.fileName
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try report.zipData().write(to: url, options: .atomic)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// The file list and the text of the selected file, exactly as it is saved.
private struct DiagnosticsFilesView: View {
    let report: DiagnosticsReport
    @Binding var selection: String?

    private var text: String {
        report.files.first { $0.name == selection }?.text ?? ""
    }

    var body: some View {
        HStack(spacing: 0) {
            List(report.files, selection: $selection) { file in
                Label(file.name, systemImage: "doc.text")
                    .tag(file.name)
            }
            .frame(width: 210)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding()
            }
            .accessibilityLabel(Text("Contents of \(selection ?? "")"))
        }
    }
}

private struct DiagnosticsButtons: View {
    let isReady: Bool
    let copied: Bool
    let copy: () -> Void
    let reportIssue: () -> Void
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack {
            Button(copied ? "Summary Copied" : "Copy Summary", action: copy)
                .help("Copy a short summary for a GitHub issue")
                .disabled(!isReady)
            Button("Report an Issue…", action: reportIssue)
                .help("Open a new GitHub issue with the summary. Attach the saved file yourself.")
                .disabled(!isReady)
            Spacer()
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
            Button("Save…", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(!isReady)
        }
    }
}
