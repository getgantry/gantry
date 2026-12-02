import Foundation
import DockerKit

/// What the Stats tab shows below the network chart: packet rates, drop and
/// error totals, a row for each protocol and the IPv6 share. Each part is
/// nil when the host does not report it (spec 028).
public struct NetworkStatsReport: Sendable, Hashable {
    public struct ProtocolRow: Sendable, Hashable, Identifiable {
        /// A fixed protocol name ("TCP", "IPv6"); not localized.
        public let name: String
        public let received: Int64
        public let sent: Int64
        public let dropped: Int64?
        public let errors: Int64?
        public var id: String { name }
    }

    public var capabilities: NetworkStatsCapabilities
    /// Packets per second between the last two samples.
    public var packetInRate: Double?
    public var packetOutRate: Double?
    /// Totals since the container started.
    public var rxDropped: Int64?
    public var txDropped: Int64?
    public var rxErrors: Int64?
    public var txErrors: Int64?
    public var protocols: [ProtocolRow]
    /// IPv6 packets as a fraction (0...1) of all IP packets.
    public var ipv6Share: Double?

    public var isEmpty: Bool { capabilities.isEmpty }

    /// Nil when the samples carry no network detail, so the UI hides it.
    public init?(samples: [ContainerStatsSample]) {
        guard let last = samples.last, !last.networkCapabilities.isEmpty else { return nil }
        capabilities = last.networkCapabilities
        let packets = last.networkPackets
        rxDropped = packets.rxDropped
        txDropped = packets.txDropped
        rxErrors = packets.rxErrors
        txErrors = packets.txErrors
        if samples.count > 1 {
            let previous = samples[samples.count - 2]
            let seconds = last.readAt.timeIntervalSince(previous.readAt)
            if seconds > 0 {
                packetInRate = Self.rate(previous.networkPackets.rxPackets, packets.rxPackets, seconds)
                packetOutRate = Self.rate(previous.networkPackets.txPackets, packets.txPackets, seconds)
            }
        }
        protocols = last.networkProtocols.map(Self.rows) ?? []
        ipv6Share = last.networkProtocols?.ipv6Share
    }

    static func rate(_ old: Int64?, _ new: Int64?, _ seconds: TimeInterval) -> Double? {
        guard let old, let new else { return nil }
        return new > old ? Double(new - old) / seconds : 0
    }

    /// TCP first (it counts both IP versions), then the IPv4 and IPv6
    /// protocols, then the IP totals. IPv6 rows are left out when absent.
    static func rows(_ stats: NetworkProtocolStats) -> [ProtocolRow] {
        let entries: [(String, NetworkProtocolCounters?)] = [
            ("TCP", stats.tcp), ("UDP", stats.udp), ("ICMP", stats.icmp),
            ("UDPv6", stats.udp6), ("ICMPv6", stats.icmp6),
            ("IPv4", stats.ip), ("IPv6", stats.ip6)
        ]
        return entries.compactMap { name, counters in
            counters.map {
                ProtocolRow(name: name, received: $0.rxPackets, sent: $0.txPackets, dropped: $0.drops, errors: $0.errors)
            }
        }
    }
}
