import SwiftUI
import AppCore

/// Settings ▸ Domains: `<container>.gantry.localhost` names, the HTTP and
/// HTTPS ports, and the local certificate authority.
struct LocalDomainsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var domains = model.localDomains
        Form {
            Section {
                Toggle("Open containers by name", isOn: $domains.isEnabled)
                PortField(title: "HTTP port", port: $domains.httpPort)
                    .disabled(!domains.isEnabled)
                ListenerStatus(state: domains.httpState)
            } header: {
                Text("Local Domains")
            } footer: {
                FooterText("Each running container with a web port gets the name container.gantry.localhost. A Compose service also gets service-project.gantry.localhost. To select the port, set the label gantry.http-port on the container.")
            }
            Section {
                Toggle("Use HTTPS", isOn: $domains.isHTTPSEnabled)
                    .disabled(!domains.isEnabled)
                PortField(title: "HTTPS port", port: $domains.httpsPort)
                    .disabled(!domains.isEnabled || !domains.isHTTPSEnabled)
                CertificateRow(domains: domains)
                if domains.isHTTPSEnabled, domains.certificateTrusted {
                    ListenerStatus(state: domains.httpsState)
                }
            } header: {
                Text("HTTPS")
            } footer: {
                FooterText("Gantry makes a certificate authority that can sign only names under gantry.localhost. After it signs one certificate for all these names, Gantry deletes its key. macOS asks you to approve the trust.")
            }
        }
        .formStyle(.grouped)
        .task { await domains.refreshCertificateState() }
    }
}

private struct FooterText: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// A port number field that commits on Return or when it loses focus.
private struct PortField: View {
    let title: LocalizedStringKey
    @Binding var port: Int

    var body: some View {
        TextField(title, value: validated, format: .number.grouping(.never))
            .frame(maxWidth: 260)
    }

    private var validated: Binding<Int> {
        Binding(
            get: { port },
            set: { if (1...65535).contains($0), $0 != port { port = $0 } }
        )
    }
}

/// The state of a listener: an icon and a text, never color only.
private struct ListenerStatus: View {
    let state: LocalDomainsController.ListenerState

    var body: some View {
        switch state {
        case .off:
            EmptyView()
        case .starting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Starting…")
            }
        case .running(let port):
            Label {
                Text("Listening on port \(String(port))")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .failed(let message):
            Label {
                Text(verbatim: message).textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
    }
}

/// The trust state of the CA and its two actions.
private struct CertificateRow: View {
    let domains: LocalDomainsController
    @State private var removeAction: DestructiveAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                status
                Spacer()
                if domains.isWorkingOnCertificate {
                    ProgressView().controlSize(.small)
                }
                buttons
            }
            if let error = domains.certificateError {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .destructiveConfirmation($removeAction) { _, _ in
            await domains.removeCertificate()
        }
    }

    @ViewBuilder
    private var status: some View {
        if domains.certificateTrusted {
            Label("Certificate trusted", systemImage: "checkmark.seal.fill")
        } else if domains.certificateExists {
            Label("Certificate not trusted", systemImage: "exclamationmark.shield")
        } else {
            Label("No certificate", systemImage: "seal")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if !domains.certificateTrusted, domains.isHTTPSEnabled {
            Button("Trust Certificate…") {
                Task { await domains.trustCertificate() }
            }
            .disabled(domains.isWorkingOnCertificate)
        }
        if domains.certificateExists {
            Button("Remove Certificate…") {
                removeAction = .removeLocalCertificate()
            }
            .disabled(domains.isWorkingOnCertificate)
        }
    }
}
