import SwiftUI
import AppCore
import DockerKit

/// Packets, drops, errors and protocols of a container (spec 028). The
/// Stats tab shows it only when the host reports these values.
struct NetworkDetailCard: View {
    let report: NetworkStatsReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Network Packets", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline)
                .foregroundStyle(.secondary)
            NetworkCounterGrid(report: report)
            if !report.protocols.isEmpty {
                Divider()
                NetworkProtocolGrid(rows: report.protocols)
            }
            NetworkDetailFooter(report: report)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: .rect(cornerRadius: 12))
    }
}

/// Packet rates and the drop and error totals, received and sent.
private struct NetworkCounterGrid: View {
    let report: NetworkStatsReport

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Text("Received").foregroundStyle(.secondary)
                Text("Sent").foregroundStyle(.secondary)
            }
            .font(.caption)
            if report.capabilities.contains(.packets) {
                row("Packet Rate", PacketFormat.rate(report.packetInRate), PacketFormat.rate(report.packetOutRate))
            }
            if report.capabilities.contains(.drops) {
                row("Dropped", PacketFormat.count(report.rxDropped), PacketFormat.count(report.txDropped))
            }
            if report.capabilities.contains(.errors) {
                row("Errors", PacketFormat.count(report.rxErrors), PacketFormat.count(report.txErrors))
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ received: String, _ sent: String) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            Text(received).monospacedDigit()
            Text(sent).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("Received \(received), sent \(sent)"))
    }
}

/// One row for each protocol: packets received and sent, drops, errors.
private struct NetworkProtocolGrid: View {
    let rows: [NetworkStatsReport.ProtocolRow]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow {
                Text("Protocol").gridColumnAlignment(.leading)
                Text("Received")
                Text("Sent")
                Text("Dropped")
                Text("Errors")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(rows) { row in
                GridRow {
                    Text(verbatim: row.name)
                    Text(PacketFormat.count(row.received))
                    Text(PacketFormat.count(row.sent))
                    Text(PacketFormat.count(row.dropped))
                    Text(PacketFormat.count(row.errors))
                }
                .monospacedDigit()
            }
        }
    }
}

private struct NetworkDetailFooter: View {
    let report: NetworkStatsReport

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let share = report.ipv6Share {
                LabeledContent("IPv6 Traffic") {
                    Text(share.formatted(.percent.precision(.fractionLength(0...1))))
                        .monospacedDigit()
                }
            }
            if report.capabilities.contains(.drops) || report.capabilities.contains(.errors)
                || !report.protocols.isEmpty {
                Text("Totals since the container started.")
            }
            if report.capabilities.contains(.protocols) {
                Text("TCP counts IPv4 and IPv6 together.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

enum PacketFormat {
    /// "12 pkt/s"; a dash when the host does not report it.
    static func rate(_ perSecond: Double?) -> String {
        guard let perSecond else { return "—" }
        let digits = perSecond < 10 && perSecond != perSecond.rounded() ? 1 : 0
        let number = perSecond.formatted(.number.precision(.fractionLength(digits)))
        return String(localized: "\(number) pkt/s")
    }

    /// VoiceOver text of a dash in a packet column.
    static func missing(_ load: ContainerLoadPoint?) -> String {
        load == nil ? String(localized: "No samples yet") : String(localized: "Not reported by this host")
    }

    static func count(_ value: Int64?) -> String {
        value.map { $0.formatted(.number.notation(.compactName)) } ?? "—"
    }
}
