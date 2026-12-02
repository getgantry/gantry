<!-- STE deviation: spec-kit template headings, product names, Swift names, JSON keys, CLI flags and paths stay verbatim. -->
# Implementation Plan: Network Packets, Drops and Protocols in Stats

**Branch**: `feat/apple-network-stats` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary

DockerKit gets `NetworkPacketCounters`, `NetworkProtocolCounters`, `NetworkProtocolStats` and `NetworkStatsCapabilities` (`Streams/NetworkStatsDetail.swift`). `ContainerStatsSample` decodes the packet, drop and error keys of each interface and the Gantry key `network_protocols`. The Apple transport reads the new values from a `container stats` entry (`AppleContainer/AppleContainerJSON+Network.swift`) and writes them into the synthesized Docker body. For a 1.7.1 entry the body has the same keys as before.

AppCore gets packet and drop rates in `ContainerCounters`, `ContainerLoadPoint` and `LoadMath`, the sort columns `packets` and `drops` in `FleetActivity`, the flags `Snapshot.showsPackets` and `showsDrops`, and `NetworkStatsReport` (the content of the Stats card). GantryMCP `fleet_activity` gives the new rates.

The app gets `NetworkDetailCard` below the charts of the Stats tab and two optional columns in the Resource Usage table.

## Research

- apple/container 1.7.1 live output and apple/container main at c1eda3d: only byte totals (see spec Context). Thus the Apple UI stays hidden; the gate is the data.
- apple/containerization 6adea566 `Sources/Containerization/ContainerStatistics.swift`: `NetworkStatistics` (`receivedPackets`, `transmittedPackets`, `receivedBytes`, `transmittedBytes`, `receivedErrors`, `transmittedErrors`, `receivedDropped`, `transmittedDropped`) and `NetworkProtocolStatistics` (`tcp`, `udp`, `icmp`, `ip`, optional `udp6`, `icmp6`, `ip6`), each a `NetworkProtocolCounters` (`receivedPackets`, `transmittedPackets`, optional `receivedBytes`, `transmittedBytes`, `receivedDrops`, `transmittedDrops`, `receivedErrors`, `transmittedErrors`). A nil counter means "no counter", not zero, so Gantry keeps it nil and shows a dash.
- Docker 29.6.2 (API 1.55) on `nettop.local`: `networks.eth0` has `rx_bytes`, `rx_packets`, `rx_errors`, `rx_dropped`, `tx_bytes`, `tx_packets`, `tx_errors`, `tx_dropped`. No protocol or IPv6 values.
- A capability check by CLI version is not possible: no CLI version has the fields. The data check needs no change when a CLI adds them, and older CLIs keep working.

## Constitution Check

- Principle I (HIG): one more card in the same style as the chart cards; Grid layout; optional table columns. No new controls.
- Principle II (logic in packages): decoding in DockerKit, rates and the report in AppCore, all with Swift Testing tests. Fixtures come from a live Docker run, a live 1.7.1 run and the upstream source types (cited).
- Principle III (no required dependencies, version-gated): Apple hosts on 1.7.1 show the same UI as before. The new values show only when the host gives them.
- Principle IV (safety): read-only. No change.
- Principle V (strings): 13 new strings in `App/Localizable.xcstrings`, 28 languages. Protocol names stay verbatim.

## Files

- `Packages/DockerKit/Sources/DockerKit/Streams/NetworkStatsDetail.swift` (new)
- `Packages/DockerKit/Sources/DockerKit/Streams/StatsSample.swift`
- `Packages/DockerKit/Sources/DockerKit/AppleContainer/AppleContainerJSON+Network.swift` (new)
- `Packages/DockerKit/Sources/DockerKit/AppleContainer/AppleContainerJSON.swift`
- `Packages/DockerKit/Tests/DockerKitTests/NetworkStatsTests.swift` (new)
- `Packages/AppCore/Sources/AppCore/LoadHistory.swift`, `FleetActivity.swift`, `NetworkStatsReport.swift` (new)
- `Packages/AppCore/Tests/AppCoreTests/NetworkStatsReportTests.swift` (new), `FleetActivityTests.swift`
- `Packages/GantryMCP/Sources/gantry-mcp/GantryTools+Activity.swift`
- `App/Views/Containers/NetworkDetailCard.swift` (new), `StatsView.swift`
- `App/Views/Usage/FleetActivityView.swift`
- `App/Localizable.xcstrings`
