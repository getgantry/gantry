import Foundation

/// Network details of a `container stats` entry beyond the two byte totals.
/// The CLI (1.7.1) does not report them yet; the library has them since
/// apple/containerization 6adea566. The reader accepts flat keys
/// (`networkRxPackets`), the library `networks` array and the library
/// `networkProtocols` object. Missing keys stay nil (spec 028).
extension AppleContainerJSON {
    /// Docker `networks.eth0` keys for the packet, drop and error counters
    /// the entry has. Empty for a 1.7.1 entry.
    static func appleInterfaceCounters(_ element: [String: Any]) -> [String: Int64] {
        let flat: [(docker: String, apple: [String])] = [
            ("rx_packets", ["networkRxPackets"]),
            ("tx_packets", ["networkTxPackets"]),
            ("rx_dropped", ["networkRxDropped", "networkRxDrops"]),
            ("tx_dropped", ["networkTxDropped", "networkTxDrops"]),
            ("rx_errors", ["networkRxErrors"]),
            ("tx_errors", ["networkTxErrors"])
        ]
        var result: [String: Int64] = [:]
        for key in flat {
            if let value = key.apple.lazy.compactMap({ counter(element[$0]) }).first {
                result[key.docker] = value
            }
        }
        guard result.isEmpty else { return result }
        // `ContainerStatistics.NetworkStatistics`, one entry per interface.
        let perInterface: [(docker: String, apple: String)] = [
            ("rx_packets", "receivedPackets"), ("tx_packets", "transmittedPackets"),
            ("rx_dropped", "receivedDropped"), ("tx_dropped", "transmittedDropped"),
            ("rx_errors", "receivedErrors"), ("tx_errors", "transmittedErrors")
        ]
        for interface in array(element["networks"]) {
            for key in perInterface {
                if let value = counter(interface[key.apple]) {
                    result[key.docker, default: 0] += value
                }
            }
        }
        return result
    }

    /// Docker-style `network_protocols` body from the library's
    /// `NetworkProtocolStatistics` object; nil when the entry has none.
    static func appleProtocolStats(_ element: [String: Any]) -> [String: Any]? {
        guard let protocols = element["networkProtocols"] as? [String: Any] else { return nil }
        let names = ["tcp", "udp", "icmp", "ip", "udp6", "icmp6", "ip6"]
        var result: [String: Any] = [:]
        for name in names {
            guard let entry = protocols[name] as? [String: Any] else { continue }
            result[name] = protocolCounters(entry)
        }
        return result.isEmpty ? nil : result
    }

    private static func protocolCounters(_ entry: [String: Any]) -> [String: Int64] {
        let keys: [(docker: String, apple: String)] = [
            ("rx_packets", "receivedPackets"), ("tx_packets", "transmittedPackets"),
            ("rx_bytes", "receivedBytes"), ("tx_bytes", "transmittedBytes"),
            ("rx_dropped", "receivedDrops"), ("tx_dropped", "transmittedDrops"),
            ("rx_errors", "receivedErrors"), ("tx_errors", "transmittedErrors")
        ]
        var result: [String: Int64] = [:]
        for key in keys {
            if let value = counter(entry[key.apple]) { result[key.docker] = value }
        }
        return result
    }

    /// A non-negative integer counter; nil for a missing key, null, a bool
    /// or text, so an absent counter never turns into a zero.
    static func counter(_ any: Any?) -> Int64? {
        guard let number = any as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value >= 0 else { return nil }
        return value >= Double(Int64.max) ? Int64.max : number.int64Value
    }
}
