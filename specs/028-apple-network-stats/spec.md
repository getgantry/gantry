<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, Swift names, JSON keys, CLI flags and paths stay verbatim. -->
# Feature Specification: Network Packets, Drops and Protocols in Stats

**Feature Branch**: `feat/apple-network-stats`

**Created**: 2026-12-02

**Status**: Implemented. The Apple UI stays hidden because apple/container 1.7.1 does not report the fields (see Context). The UI check of the Docker card passed on 2026-12-03 (tasks.md T019).

**Input**: User description: "apple/containerization merged per-protocol network stats, dropped-packet counters and IPv6 counting (#963, #964, #969). Check what apple/container 1.7.1 `container stats --format json` gives. If the fields are there, show them in the container Stats tab for Apple hosts and in the fleet Resource Usage table, with decoding tolerant of missing fields. If 1.7.1 does not expose them yet, ship the decoder with fixtures built from the upstream source types behind a capability check and keep the UI hidden until the fields arrive. Also check Docker hosts' network stats show the same fields where the Engine gives them."

## Context

apple/containerization added these values to `ContainerStatistics`:

- #963 (merge commit 109beaf7): `networkProtocols` with TCP, UDP, ICMP and IP counters (`NetworkProtocolCounters`: packets, bytes, drops, errors).
- #964 (merge commit c411138b): `receivedDropped` and `transmittedDropped` for each interface (`NetworkStatistics`).
- #969 (merge commit 6adea566): IPv6 counters `udp6`, `icmp6` and `ip6`.

Live check on this Mac, apple/container 1.7.1 (commit a15b460), 2026-12-02: an `alpine` container did a `wget` and a `ping`. `container stats --no-stream --format json` gave only these keys: `id`, `cpuUsageUsec`, `cpuUtilization`, `memoryUsageBytes`, `memoryLimitBytes`, `networkRxBytes`, `networkTxBytes`, `blockReadBytes`, `blockWriteBytes`, `numProcesses`. The YAML format gave the same keys.

apple/container main (c1eda3d, 2026-12-02) has the same `ContainerStats` struct (`Sources/ContainerResource/Container/ContainerStats.swift`). `RuntimeService` sums `receivedBytes` and `transmittedBytes` and drops the other library values. Thus no released or unreleased CLI gives the new values today.

Docker Engine 29.6.2 (API 1.55) on `nettop.local` gives `rx_packets`, `tx_packets`, `rx_errors`, `tx_errors`, `rx_dropped` and `tx_dropped` for each interface in `GET /containers/{id}/stats`. It gives no counters for each protocol and no IPv6 split.

## User Scenarios and Testing

### User Story 1 - Packets, drops and errors on a Docker host (Priority: P1)

A user opens the Stats tab of a running container on a Docker host. Below the four charts, a "Network Packets" card shows the packet rate (received and sent), and the totals of dropped packets and errors.

**Independent Test**: On a Docker host, open the Stats tab of a container that does network traffic. The card shows a packet rate above 0 and the drop and error totals.

**Acceptance Scenarios**:

1. **Given** a Docker stats sample with `rx_packets` and `tx_packets`, **When** the Stats tab has two samples, **Then** the card shows the packets per second for each direction.
2. **Given** a sample with `rx_dropped` and `tx_dropped`, **When** the card shows, **Then** it shows the totals since the container started and says so.
3. **Given** a container with more than one interface, **When** Gantry decodes the sample, **Then** the counters are the sums of all interfaces.

### User Story 2 - Packets and drops in Resource Usage (Priority: P2)

The Resource Usage table (spec 006) has a "Packets" column (received and sent per second) and a "Dropped" column (dropped packets per second) when a connected host reports these values.

**Acceptance Scenarios**:

1. **Given** only Apple hosts with apple/container 1.7.1, **When** the user opens Resource Usage, **Then** the table has no "Packets" and no "Dropped" column.
2. **Given** a Docker host and an Apple host, **When** the table shows, **Then** the columns show, the Docker rows have values, and the Apple rows show a dash. VoiceOver reads "Not reported by this host" for the dash.
3. **Given** the columns show, **When** the user clicks a column header, **Then** the table sorts by it; rows without a value come last.
4. The MCP tool `fleet_activity` accepts `packets` and `drops` as sort columns and gives `packetsInPerSecond`, `packetsOutPerSecond` and `droppedPacketsPerSecond` where the host reports them.

### User Story 3 - Protocols and IPv6 on an Apple host (Priority: P3, waits for the CLI)

When a later apple/container CLI reports the library values, the "Network Packets" card on an Apple host also shows a row for each protocol (TCP, UDP, ICMP, UDPv6, ICMPv6, IPv4, IPv6) with the packets received and sent, the drops and the errors, and the IPv6 part of all IP packets.

**Acceptance Scenarios**:

1. **Given** an apple/container 1.7.1 entry, **When** the Stats tab shows, **Then** the card does not show. The four charts do not change.
2. **Given** an entry with `networkProtocols` (fixture from the library types at 6adea566), **When** Gantry decodes it, **Then** the card shows the protocol rows. A counter that the library leaves nil shows a dash, not 0.
3. **Given** an entry without `udp6`, `icmp6` and `ip6`, **When** the card shows, **Then** it has no IPv6 rows and no IPv6 share.
4. **Given** the protocol rows show, **When** the user reads the card, **Then** a note says that TCP counts IPv4 and IPv6 together.

### Edge Cases

- A counter goes down (the container restarted): the rate is 0, not negative.
- Only one sample: the totals show, the rates show a dash.
- A counter in the CLI JSON is null, a bool, text or negative: Gantry treats it as absent.
- The CLI uses flat keys (`networkRxPackets`, `networkRxDropped`) or the library `networks` array: Gantry reads both. Flat keys win.

## Requirements

- **FR-001**: `ContainerStatsSample` MUST decode `rx_packets`, `tx_packets`, `rx_dropped`, `tx_dropped`, `rx_errors` and `tx_errors`, summed over all interfaces. A counter that no interface reports MUST stay nil.
- **FR-002**: `ContainerStatsSample` MUST decode the per-protocol counters from `network_protocols` (a Gantry key that the Apple transport writes). Docker does not send it.
- **FR-003**: The Apple transport MUST copy the packet, drop and error counters and the protocol counters from a `container stats` entry when the entry has them, and MUST give the same body as before when it does not.
- **FR-004**: `NetworkStatsCapabilities` (packets, drops, errors, protocols, ipv6) MUST come from the values in the sample. The UI MUST show a value only when its capability is set. No CLI version check: the data is the check, so a CLI that adds the fields turns the UI on with no Gantry change.
- **FR-005**: The Stats tab MUST show the "Network Packets" card only when the sample has a capability.
- **FR-006**: Resource Usage MUST show the "Packets" and "Dropped" columns only when a row has the value.
- **FR-007**: Every new string MUST be in the String Catalog in all 28 languages.

## Success Criteria

- **SC-001**: On apple/container 1.7.1 the Stats tab and Resource Usage look the same as before this change.
- **SC-002**: On a Docker host the Stats tab shows the packet rate and the drop and error totals, and the values match `GET /containers/{id}/stats`.
- **SC-003**: The decoder tests pass with a live Docker 29.6.2 sample, a live apple/container 1.7.1 entry and entries built from the apple/containerization types at 6adea566.

## Assumptions

- The CLI key names are not known yet. The reader accepts the library property names (`receivedPackets`, `receivedDropped`, `networkProtocols.tcp.receivedDrops`) and flat names in the style of `networkRxBytes`. If the CLI uses other names, only `AppleContainerJSON+Network.swift` and its fixtures change.
- The protocol counters are for the network namespace, not for one container. All containers in one VM share them. apple/container runs one container in each VM, so the values are for the container.
