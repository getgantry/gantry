import Foundation
import Testing
@testable import DockerKit

// Spec 028. Fixtures: a live Docker 29.6.2 sample from nettop.local, a live
// apple/container 1.7.1 entry from this Mac, and entries built from the
// apple/containerization types at commit 6adea566 (#963, #964, #969).

/// `GET /containers/{id}/stats?stream=false`, Docker 29.6.2 (API 1.55), after wget and ping.
private let dockerLiveStats = #"{"read":"2026-12-02T21:51:27.7761377Z","cpu_stats":{"cpu_usage":{"total_usage":80317000},"system_cpu_usage":2619953157000,"online_cpus":4},"precpu_stats":{"cpu_usage":{"total_usage":0}},"memory_stats":{"usage":1200000,"limit":8000000000},"networks":{"eth0":{"rx_bytes":557025,"rx_packets":394,"rx_errors":0,"rx_dropped":0,"tx_bytes":24182,"tx_packets":359,"tx_errors":0,"tx_dropped":0}},"pids_stats":{"current":1}}"#

/// `container stats --no-stream --format json`, apple/container 1.7.1, after wget and ping.
private let apple171Entry = #"{"blockReadBytes":1687552,"blockWriteBytes":0,"cpuUsageUsec":9426,"cpuUtilization":0,"id":"g31-netstats-probe","memoryLimitBytes":1073741824,"memoryUsageBytes":2613248,"networkRxBytes":586949,"networkTxBytes":17027,"numProcesses":1}"#

/// A 1.7.1 entry plus the library fields: `networks` ([NetworkStatistics]) and
/// `networkProtocols` (NetworkProtocolStatistics) with their Swift property names.
private let appleLibraryEntry = #"""
{"id":"web","cpuUsageUsec":1000,"memoryUsageBytes":1,"memoryLimitBytes":2,"networkRxBytes":3000,"networkTxBytes":2000,"blockReadBytes":0,"blockWriteBytes":0,"numProcesses":1,
 "networks":[
  {"interface":"eth0","receivedPackets":40,"transmittedPackets":30,"receivedBytes":2500,"transmittedBytes":1800,"receivedErrors":1,"transmittedErrors":0,"receivedDropped":2,"transmittedDropped":0},
  {"interface":"eth1","receivedPackets":10,"transmittedPackets":5,"receivedBytes":500,"transmittedBytes":200,"receivedDropped":1,"transmittedDropped":1}
 ],
 "networkProtocols":{
  "tcp":{"receivedPackets":30,"transmittedPackets":25,"receivedDrops":3,"receivedErrors":0},
  "udp":{"receivedPackets":12,"transmittedPackets":6,"receivedDrops":1,"transmittedDrops":0,"receivedErrors":0},
  "icmp":{"receivedPackets":3,"transmittedPackets":3,"receivedErrors":0,"transmittedErrors":0},
  "ip":{"receivedPackets":45,"transmittedPackets":34,"receivedBytes":2800,"transmittedBytes":1900,"receivedDrops":0,"transmittedDrops":0,"receivedErrors":0,"transmittedErrors":0},
  "udp6":{"receivedPackets":2,"transmittedPackets":2},
  "icmp6":{"receivedPackets":4,"transmittedPackets":4},
  "ip6":{"receivedPackets":11,"transmittedPackets":10,"receivedBytes":900,"transmittedBytes":800}
 }}
"""#

/// The library without IPv6 statistics: `udp6`, `icmp6` and `ip6` are absent.
private let appleNoIPv6Entry = #"{"id":"v4","networkRxBytes":10,"networkTxBytes":10,"networkProtocols":{"tcp":{"receivedPackets":1,"transmittedPackets":1},"udp":{"receivedPackets":0,"transmittedPackets":0},"icmp":{"receivedPackets":0,"transmittedPackets":0},"ip":{"receivedPackets":1,"transmittedPackets":1}}}"#

private func entry(_ json: String) throws -> [String: Any] {
    try #require(try AppleContainerJSON.decode(Data(json.utf8)) as? [String: Any])
}

private func sample(fromApple json: String) throws -> ContainerStatsSample {
    let body = try AppleContainerJSON.statsBody(fromAppleStats: try entry(json), onlineCPUs: 4, monotonicNanoseconds: 1_000_000_000)
    return try JSONDecoder().decode(ContainerStatsSample.self, from: body)
}

@Test func dockerStatsDecodePacketsDropsAndErrors() throws {
    let s = try JSONDecoder().decode(ContainerStatsSample.self, from: Data(dockerLiveStats.utf8))
    #expect(s.networkRxBytes == 557025)
    #expect(s.networkPackets == NetworkPacketCounters(
        rxPackets: 394, txPackets: 359, rxDropped: 0, txDropped: 0, rxErrors: 0, txErrors: 0
    ))
    #expect(s.networkProtocols == nil)
    #expect(s.networkCapabilities == [.packets, .drops, .errors])
}

@Test func dockerStatsSumInterfaces() throws {
    let json = #"{"networks":{"eth0":{"rx_bytes":1,"tx_bytes":1,"rx_packets":5,"tx_packets":4,"rx_dropped":1},"eth1":{"rx_bytes":2,"tx_bytes":2,"rx_packets":7,"tx_packets":1,"rx_dropped":2}}}"#
    let s = try JSONDecoder().decode(ContainerStatsSample.self, from: Data(json.utf8))
    #expect(s.networkRxBytes == 3)
    #expect(s.networkPackets.rxPackets == 12)
    #expect(s.networkPackets.txPackets == 5)
    #expect(s.networkPackets.rxDropped == 3)
    #expect(s.networkPackets.txDropped == nil)
    #expect(s.networkPackets.totalDropped == 3)
    #expect(s.networkPackets.rxErrors == nil)
    #expect(s.networkCapabilities == [.packets, .drops])
}

@Test func dockerStatsWithoutNetworksHaveNoCapabilities() throws {
    let s = try JSONDecoder().decode(ContainerStatsSample.self, from: Data(#"{"read":""}"#.utf8))
    #expect(s.networkPackets == NetworkPacketCounters())
    #expect(s.networkCapabilities.isEmpty)
}

@Test func apple171EntryHasOnlyBytes() throws {
    let s = try sample(fromApple: apple171Entry)
    #expect(s.networkRxBytes == 586949)
    #expect(s.networkTxBytes == 17027)
    #expect(s.networkPackets == NetworkPacketCounters())
    #expect(s.networkProtocols == nil)
    #expect(s.networkCapabilities.isEmpty)
}

@Test func appleLibraryEntrySumsInterfaces() throws {
    let s = try sample(fromApple: appleLibraryEntry)
    #expect(s.networkRxBytes == 3000)
    #expect(s.networkPackets == NetworkPacketCounters(
        rxPackets: 50, txPackets: 35, rxDropped: 3, txDropped: 1, rxErrors: 1, txErrors: 0
    ))
}

@Test func appleLibraryEntryDecodesProtocols() throws {
    let s = try sample(fromApple: appleLibraryEntry)
    let p = try #require(s.networkProtocols)
    #expect(p.tcp.rxPackets == 30)
    #expect(p.tcp.rxDrops == 3)
    #expect(p.tcp.txDrops == nil)
    #expect(p.tcp.rxBytes == nil)
    #expect(p.icmp.drops == nil)
    #expect(p.icmp.errors == 0)
    #expect(p.ip.rxBytes == 2800)
    #expect(p.ip6?.packets == 21)
    #expect(p.udp6?.rxPackets == 2)
    #expect(s.networkCapabilities == [.packets, .drops, .errors, .protocols, .ipv6])
    // 21 IPv6 packets of 79 + 21 IP packets.
    #expect(abs((p.ipv6Share ?? 0) - 0.21) < 0.0001)
}

@Test func appleEntryWithoutIPv6HasNoShare() throws {
    let s = try sample(fromApple: appleNoIPv6Entry)
    let p = try #require(s.networkProtocols)
    #expect(p.ip6 == nil)
    #expect(p.ipv6Share == nil)
    #expect(s.networkCapabilities == [.protocols])
}

@Test func appleFlatKeysWinOverNetworksArray() throws {
    let json = #"{"id":"a","networkRxBytes":1,"networkTxBytes":1,"networkRxPackets":9,"networkTxPackets":8,"networkRxDrops":2,"networks":[{"receivedPackets":100}]}"#
    let s = try sample(fromApple: json)
    #expect(s.networkPackets == NetworkPacketCounters(rxPackets: 9, txPackets: 8, rxDropped: 2))
}

@Test func appleCounterRejectsBadValues() {
    #expect(AppleContainerJSON.counter(nil) == nil)
    #expect(AppleContainerJSON.counter(NSNull()) == nil)
    #expect(AppleContainerJSON.counter(true) == nil)
    #expect(AppleContainerJSON.counter("12") == nil)
    #expect(AppleContainerJSON.counter(-1) == nil)
    #expect(AppleContainerJSON.counter(0) == 0)
    #expect(AppleContainerJSON.counter(Double(UInt64.max)) == Int64.max)
}

@Test func ipv6ShareIsNilBeforeTraffic() {
    let zero = NetworkProtocolCounters()
    let p = NetworkProtocolStats(tcp: zero, udp: zero, icmp: zero, ip: zero, ip6: zero)
    #expect(p.ipv6Share == nil)
}
