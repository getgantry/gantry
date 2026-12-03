import SwiftUI
import AppCore

/// The welcome card of the dashboard: shown when Gantry finds Docker
/// Desktop, OrbStack, Colima or Rancher Desktop, until the user closes it.
/// The dashboard finds the tools: a `.task` on an empty view does not run.
struct MigrationWelcomeCard: View {
    let tools: [DockerTool]
    @AppStorage(MigrationWelcomeCard.dismissedKey) private var dismissed = false

    static let dismissedKey = "migrationCardDismissed"

    /// The tools to show, or none when the user closed the card.
    static func detect() async -> [DockerTool] {
        guard !UserDefaults.standard.bool(forKey: dismissedKey) else { return [] }
        return await Task.detached { MigrationDetector.detect().tools.map(\.tool) }.value
    }

    var body: some View {
        if !dismissed, !tools.isEmpty { card }
    }

    private var names: String {
        tools.map(\.displayName).formatted(.list(type: .and))
    }

    private var card: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "shippingbox.and.arrow.backward")
                .font(.title).foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Gantry").font(.headline)
                Text("Gantry found \(names) on this Mac. Add the engines as hosts, and copy images and volumes to Apple containers.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Move from Docker Desktop or OrbStack…") {
                    NotificationCenter.default.post(name: .gantryShowMigration, object: nil)
                }
            }
            Spacer()
            Button {
                dismissed = true
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "Close"))
            .help(String(localized: "Close"))
        }
        .padding(Spacing.m)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}
