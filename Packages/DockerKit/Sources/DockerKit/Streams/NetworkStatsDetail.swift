import Foundation

/// Packet, drop and error counters summed over all interfaces of a container.
/// A field is nil when no interface reported it: Docker Engine gives all six,
/// apple/container 1.7.1 gives none of them.
public struct NetworkPacketCounters: Sendable, Hashable {
    public var rxPackets: Int64?
    public var txPackets: Int64?
    public var rxDropped: Int64?
    public var txDropped: Int64?
    public var rxErrors: Int64?
    public var txErrors: Int64?

    public init(
        rxPackets: Int64? = nil, txPackets: Int64? = nil,
        rxDropped: Int64? = nil, txDropped: Int64? = nil,
        rxErrors: Int64? = nil, txErrors: Int64? = nil
    ) {
        self.rxPackets = rxPackets
        self.txPackets = txPackets
        self.rxDropped = rxDropped
        self.txDropped = txDropped
        self.rxErrors = rxErrors
        self.txErrors = txErrors
    }

    public var hasPackets: Bool { rxPackets != nil || txPackets != nil }
    public var hasDrops: Bool { rxDropped != nil || txDropped != nil }
    public var hasErrors: Bool { rxErrors != nil || txErrors != nil }

    /// Received plus sent drops; nil when neither side is known.
    public var totalDropped: Int64? { Self.sum(rxDropped, txDropped) }
    public var totalErrors: Int64? { Self.sum(rxErrors, txErrors) }

    static func sum(_ a: Int64?, _ b: Int64?) -> Int64? {
        guard a != nil || b != nil else { return nil }
        return (a ?? 0) + (b ?? 0)
    }
}

/// Counters of one protocol, as apple/containerization reports them
/// (`ContainerStatistics.NetworkProtocolCounters`, commit 6adea566). Bytes,
/// drops and errors are nil when the kernel has no counter for the protocol.
public struct NetworkProtocolCounters: Sendable, Hashable, Codable {
    public var rxPackets: Int64
    public var txPackets: Int64
    public var rxBytes: Int64?
    public var txBytes: Int64?
    public var rxDrops: Int64?
    public var txDrops: Int64?
    public var rxErrors: Int64?
    public var txErrors: Int64?

    public init(
        rxPackets: Int64 = 0, txPackets: Int64 = 0, rxBytes: Int64? = nil, txBytes: Int64? = nil,
        rxDrops: Int64? = nil, txDrops: Int64? = nil, rxErrors: Int64? = nil, txErrors: Int64? = nil
    ) {
        self.rxPackets = rxPackets
        self.txPackets = txPackets
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.rxDrops = rxDrops
        self.txDrops = txDrops
        self.rxErrors = rxErrors
        self.txErrors = txErrors
    }

    public var packets: Int64 { rxPackets + txPackets }
    public var drops: Int64? { NetworkPacketCounters.sum(rxDrops, txDrops) }
    public var errors: Int64? { NetworkPacketCounters.sum(rxErrors, txErrors) }

    enum CodingKeys: String, CodingKey {
        case rxPackets = "rx_packets", txPackets = "tx_packets"
        case rxBytes = "rx_bytes", txBytes = "tx_bytes"
        case rxDrops = "rx_dropped", txDrops = "tx_dropped"
        case rxErrors = "rx_errors", txErrors = "tx_errors"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rxPackets = try c.decodeIfPresent(Int64.self, forKey: .rxPackets) ?? 0
        txPackets = try c.decodeIfPresent(Int64.self, forKey: .txPackets) ?? 0
        rxBytes = try c.decodeIfPresent(Int64.self, forKey: .rxBytes)
        txBytes = try c.decodeIfPresent(Int64.self, forKey: .txBytes)
        rxDrops = try c.decodeIfPresent(Int64.self, forKey: .rxDrops)
        txDrops = try c.decodeIfPresent(Int64.self, forKey: .txDrops)
        rxErrors = try c.decodeIfPresent(Int64.self, forKey: .rxErrors)
        txErrors = try c.decodeIfPresent(Int64.self, forKey: .txErrors)
    }
}

/// Per-protocol traffic of the network namespace of a container. Only
/// apple/containerization has it; the Docker Engine API does not. TCP holds
/// IPv4 and IPv6 together; the IPv6 entries are nil without IPv6 statistics.
public struct NetworkProtocolStats: Sendable, Hashable, Codable {
    public var tcp: NetworkProtocolCounters
    public var udp: NetworkProtocolCounters
    public var icmp: NetworkProtocolCounters
    public var ip: NetworkProtocolCounters
    public var udp6: NetworkProtocolCounters?
    public var icmp6: NetworkProtocolCounters?
    public var ip6: NetworkProtocolCounters?

    public init(
        tcp: NetworkProtocolCounters, udp: NetworkProtocolCounters,
        icmp: NetworkProtocolCounters, ip: NetworkProtocolCounters,
        udp6: NetworkProtocolCounters? = nil, icmp6: NetworkProtocolCounters? = nil,
        ip6: NetworkProtocolCounters? = nil
    ) {
        self.tcp = tcp
        self.udp = udp
        self.icmp = icmp
        self.ip = ip
        self.udp6 = udp6
        self.icmp6 = icmp6
        self.ip6 = ip6
    }

    public var hasIPv6: Bool { ip6 != nil }

    /// IPv6 packets as a fraction (0...1) of all IP packets. Nil without
    /// IPv6 statistics or before any IP packet.
    public var ipv6Share: Double? {
        guard let ip6 else { return nil }
        let total = ip.packets + ip6.packets
        return total > 0 ? Double(ip6.packets) / Double(total) : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let empty = NetworkProtocolCounters()
        tcp = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .tcp) ?? empty
        udp = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .udp) ?? empty
        icmp = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .icmp) ?? empty
        ip = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .ip) ?? empty
        udp6 = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .udp6)
        icmp6 = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .icmp6)
        ip6 = try c.decodeIfPresent(NetworkProtocolCounters.self, forKey: .ip6)
    }
}

/// Which network details a stats sample has. The UI shows a detail only
/// when its flag is set, so a host that does not report it shows nothing.
public struct NetworkStatsCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let packets = NetworkStatsCapabilities(rawValue: 1 << 0)
    public static let drops = NetworkStatsCapabilities(rawValue: 1 << 1)
    public static let errors = NetworkStatsCapabilities(rawValue: 1 << 2)
    public static let protocols = NetworkStatsCapabilities(rawValue: 1 << 3)
    public static let ipv6 = NetworkStatsCapabilities(rawValue: 1 << 4)
}

extension ContainerStatsSample {
    public var networkCapabilities: NetworkStatsCapabilities {
        var caps: NetworkStatsCapabilities = []
        if networkPackets.hasPackets { caps.insert(.packets) }
        if networkPackets.hasDrops { caps.insert(.drops) }
        if networkPackets.hasErrors { caps.insert(.errors) }
        if let networkProtocols {
            caps.insert(.protocols)
            if networkProtocols.hasIPv6 { caps.insert(.ipv6) }
        }
        return caps
    }
}
