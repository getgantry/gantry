import SwiftUI
import AppCore

/// Settings for Ask Gantry, shown in the Agents pane.
struct AskSettingsSection: View {
    @AppStorage(AskSettings.enabledKey) private var enabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(String(localized: "Ask Gantry"), systemImage: "apple.intelligence")
                .font(.headline)
            Text("Ask about a host in the ⌘K palette, or ask for a change. Gantry sends the request and a summary of the host to the on-device model. The data stays on this Mac. Changes run only after you click Run.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(String(localized: "Show Ask Gantry in the command palette"), isOn: $enabled)
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String {
        switch AskFactory.availability() {
        case .available: String(localized: "Ready: on-device model")
        case .unavailable(let reason): AskTexts.detail(for: reason)
        }
    }
}
