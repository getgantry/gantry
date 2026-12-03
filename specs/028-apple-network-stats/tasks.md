<!-- STE deviation: spec-kit template headings, task format, product names, Swift names, JSON keys, CLI flags and paths stay verbatim. -->
# Tasks: Network Packets, Drops and Protocols in Stats

**Input**: `/specs/028-apple-network-stats/`

## Phase 1: Research

- [x] T001 Live check of apple/container 1.7.1 on this Mac: `alpine` with `wget` and `ping`, then `container stats --no-stream --format json` and `--format yaml`. Result: only byte totals.
- [x] T002 Read apple/container main (c1eda3d) `ContainerStats` and `RuntimeService`, and apple/containerization #963, #964, #969 (6adea566) `ContainerStatistics.swift`
- [x] T003 Live check of Docker 29.6.2 on `nettop.local`: `GET /containers/{id}/stats?stream=false` after `wget` and `ping`. Result: packets, errors and drops for each interface, no protocols.

## Phase 2: Foundational (DockerKit)

- [x] T004 Add `NetworkPacketCounters`, `NetworkProtocolCounters`, `NetworkProtocolStats`, `NetworkStatsCapabilities` and `ContainerStatsSample.networkCapabilities` (`Packages/DockerKit/Sources/DockerKit/Streams/NetworkStatsDetail.swift`)
- [x] T005 Decode the packet, drop and error keys of each interface and `network_protocols` in `ContainerStatsSample` (`Streams/StatsSample.swift`)
- [x] T006 Read flat keys, the library `networks` array and `networkProtocols` from an Apple stats entry; write them into the synthesized Docker body (`AppleContainer/AppleContainerJSON+Network.swift`, `AppleContainerJSON.swift`)
- [x] T007 Tests with the live Docker 29.6.2 sample, the live 1.7.1 entry and entries from the 6adea566 types: sums, nil for absent counters, no IPv6, bad values, flat keys first (`Packages/DockerKit/Tests/DockerKitTests/NetworkStatsTests.swift`)

## Phase 3: User Story 1 - Stats tab (P1) and User Story 3 - Protocols (P3)

- [x] T008 [US1] [US3] Add `NetworkStatsReport`: packet rates of the last two samples, drop and error totals, protocol rows in a fixed order, IPv6 share (`Packages/AppCore/Sources/AppCore/NetworkStatsReport.swift`)
- [x] T009 [US1] [US3] Add `NetworkDetailCard` below the charts; it shows only the rows of the set capabilities, and only when the report exists (`App/Views/Containers/NetworkDetailCard.swift`, `StatsView.swift`)

## Phase 4: User Story 2 - Resource Usage (P2)

- [x] T010 [US2] Add the packet counters to `ContainerCounters`, the packet and drop rates to `ContainerLoadPoint` and `LoadMath.point` (`Packages/AppCore/Sources/AppCore/LoadHistory.swift`)
- [x] T011 [US2] Add the sort columns `packets` and `drops`, and `Snapshot.showsPackets` and `showsDrops` (`FleetActivity.swift`)
- [x] T012 [US2] Add the optional "Packets" and "Dropped" columns; VoiceOver reads "Not reported by this host" for a dash of a sampled row (`App/Views/Usage/FleetActivityView.swift`)
- [x] T013 [US2] Give the packet and drop rates in the MCP tool `fleet_activity` (`Packages/GantryMCP/Sources/gantry-mcp/GantryTools+Activity.swift`)
- [x] T014 Tests of the report, the rates, the columns and the sort (`Packages/AppCore/Tests/AppCoreTests/NetworkStatsReportTests.swift`, `FleetActivityTests.swift`)

## Phase 5: Polish

- [x] T015 Add 13 strings in 28 languages to `App/Localizable.xcstrings`; `python3 scripts/check-localization.py` shows 0 problems
- [x] T016 Check the Resource Usage columns in a running Debug build with `nettop.local` (Docker 29.6.2) and the Apple host: the "Packets" column shows packet rates for the Docker rows (for example 365 pkt/s for a container that runs `ping` and `wget`).
- [x] T019 Check the "Network Packets" card in the Stats tab of a running Debug build. Open: the card is below the four charts, `gantry-ctl` cannot scroll, and the screen was locked, so `orca computer` could not scroll. The snapshot shows the Stats tab of the Docker container above the card.
  - GUI check 2026-12-03, gui-checks/shots/028/01-stats-card.png: Network Packets card of a nettop container.
- [x] T017 Run the DockerKit, AppCore and GantryMCP test suites; build the app
- [ ] T018 When an apple/container release reports the fields: copy a live entry into the fixtures, check the key names in `AppleContainerJSON+Network.swift`, and check the card on an Apple host. Open: no CLI release has the fields (1.7.1 and main at c1eda3d).
