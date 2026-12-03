import Foundation
import Testing
import DockerKit
@testable import AppCore

// Spec 028: packet and drop rates in the load points, the network report of
// the Stats tab, and the packet and drop columns of Resource Usage.

private func dockerSample(at second: Int, rx: Int, tx: Int, dropped: Int) throws -> ContainerStatsSample {
    let json = """
    {"read":"2026-12-02T21:51:\(String(format: "%02d", second)).000000000Z",
     "networks":{"eth0":{"rx_bytes":100,"tx_bytes":100,"rx_packets":\(rx),"tx_packets":\(tx),
     "rx_dropped":\(dropped),"tx_dropped":0,"rx_errors":0,"tx_errors":1}}}
    """
    return try JSONDecoder().decode(ContainerStatsSample.self, from: Data(json.utf8))
}

private func appleSample(protocols: String?) throws -> ContainerStatsSample {
    let extra = protocols.map { #","network_protocols":\#($0)"# } ?? ""
    let json = #"{"read":"","networks":{"eth0":{"rx_bytes":1,"tx_bytes":1}}\#(extra)}"#
    return try JSONDecoder().decode(ContainerStatsSample.self, from: Data(json.utf8))
}

@Suite struct NetworkStatsReportTests {
    @Test func appleByteOnlySamplesGiveNoReport() throws {
        #expect(NetworkStatsReport(samples: [try appleSample(protocols: nil)]) == nil)
        #expect(NetworkStatsReport(samples: []) == nil)
    }

    @Test func dockerSamplesGivePacketRatesAndTotals() throws {
        let samples = [
            try dockerSample(at: 10, rx: 100, tx: 50, dropped: 1),
            try dockerSample(at: 12, rx: 140, tx: 60, dropped: 3)
        ]
        let report = try #require(NetworkStatsReport(samples: samples))
        #expect(report.capabilities == [.packets, .drops, .errors])
        #expect(report.packetInRate == 20)
        #expect(report.packetOutRate == 5)
        #expect(report.rxDropped == 3)
        #expect(report.txErrors == 1)
        #expect(report.protocols.isEmpty)
        #expect(report.ipv6Share == nil)
    }

    @Test func oneSampleHasTotalsButNoRates() throws {
        let report = try #require(NetworkStatsReport(samples: [try dockerSample(at: 1, rx: 5, tx: 5, dropped: 0)]))
        #expect(report.packetInRate == nil)
        #expect(report.rxDropped == 0)
    }

    @Test func protocolRowsInOrderAndIPv6Share() throws {
        let protocols = """
        {"tcp":{"rx_packets":30,"tx_packets":25,"rx_dropped":3},"udp":{"rx_packets":12,"tx_packets":6},
         "icmp":{"rx_packets":3,"tx_packets":3,"rx_errors":0,"tx_errors":0},
         "ip":{"rx_packets":45,"tx_packets":35},"ip6":{"rx_packets":10,"tx_packets":10}}
        """
        let report = try #require(NetworkStatsReport(samples: [try appleSample(protocols: protocols)]))
        #expect(report.capabilities == [.protocols, .ipv6])
        #expect(report.protocols.map(\.name) == ["TCP", "UDP", "ICMP", "IPv4", "IPv6"])
        #expect(report.protocols[0].dropped == 3)
        #expect(report.protocols[1].dropped == nil)
        #expect(report.protocols[2].errors == 0)
        #expect(report.ipv6Share == 0.2)
    }
}

@Suite struct PacketLoadTests {
    private func counters(_ seconds: TimeInterval, packets: NetworkPacketCounters) -> ContainerCounters {
        ContainerCounters(
            date: Date(timeIntervalSince1970: seconds), cpuTotal: 0, systemCPU: 0, onlineCPUs: 1,
            memoryBytes: 0, networkPackets: packets
        )
    }

    @Test func packetAndDropRatesFromDeltas() {
        let point = LoadMath.point(
            previous: counters(0, packets: NetworkPacketCounters(rxPackets: 100, txPackets: 10, rxDropped: 0, txDropped: 0)),
            current: counters(5, packets: NetworkPacketCounters(rxPackets: 150, txPackets: 20, rxDropped: 4, txDropped: 1))
        )
        #expect(point.packetInRate == 10)
        #expect(point.packetOutRate == 2)
        #expect(point.packetRate == 12)
        #expect(point.dropRate == 1)
    }

    @Test func hostWithoutPacketsHasNilRates() {
        let point = LoadMath.point(previous: counters(0, packets: .init()), current: counters(5, packets: .init()))
        #expect(point.packetInRate == nil)
        #expect(point.packetRate == nil)
        #expect(point.dropRate == nil)
    }

    @Test func counterResetGivesZero() {
        let point = LoadMath.point(
            previous: counters(0, packets: NetworkPacketCounters(rxPackets: 900, txPackets: 900)),
            current: counters(1, packets: NetworkPacketCounters(rxPackets: 3, txPackets: 3))
        )
        #expect(point.packetInRate == 0)
    }

    @Test func columnsShowOnlyWhenARowHasValues() {
        let host = UUID()
        func row(_ id: String, packets: Double?, drops: Double?) -> FleetActivity.Row {
            let load = ContainerLoadPoint(date: .now, cpuPercent: 0, memoryBytes: 0, packetInRate: packets, dropRate: drops)
            return FleetActivity.Row(
                hostID: host, hostName: "h", isAppleContainer: packets == nil,
                containerID: id, name: id, image: "i", load: load, uptime: nil
            )
        }
        let apple = FleetActivity.Snapshot(rows: [row("a", packets: nil, drops: nil)])
        #expect(!apple.showsPackets)
        #expect(!apple.showsDrops)
        let mixed = FleetActivity.Snapshot(rows: [row("a", packets: nil, drops: nil), row("d", packets: 8, drops: 0.5)])
        #expect(mixed.showsPackets)
        #expect(mixed.showsDrops)
        let sorted = FleetActivity.sorted(mixed.rows, using: [FleetActivity.Comparator(.packets)])
        #expect(sorted.map(\.name) == ["d", "a"])
    }
}
