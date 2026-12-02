import SwiftUI
import Charts
import AppCore
import DockerKit

// MARK: - Fleet dashboard

/// Cross-host dashboard: a fleet status banner plus one live card per host
/// with CPU/memory sparklines, the container state breakdown, and quick
/// navigation into the host's sections.
///
/// Pure reader: the load history behind the sparklines is sampled by each
/// `HostSession` for the lifetime of its connection, so the dashboard is
/// fully populated the moment it appears and survives navigation.
struct FleetDashboardView: View {
    @Environment(AppModel.self) private var model
    /// Jumps to a sidebar section of a host, optionally selecting a detail item.
    let navigate: (UUID, HostSection, DetailSelection?) -> Void
    /// Docker tools on this Mac, for the welcome card (spec 026).
    @State private var migrationTools: [DockerTool] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                MigrationWelcomeCard(tools: migrationTools)
                fleetBanner
                FleetIssuesView(navigate: navigate)
                LazyVGrid(columns: hostColumns, spacing: Spacing.m) {
                    ForEach(model.sessions) { session in
                        HostCard(session: session, navigate: navigate)
                    }
                }
                RecentActivityCard(operations: model.operations)
            }
            .padding(Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Dashboard")
        .task { migrationTools = await MigrationWelcomeCard.detect() }
    }

    /// One host fills the width. Several hosts share it, at least 380 pt each.
    private var hostColumns: [GridItem] {
        model.sessions.count == 1
            ? [GridItem(.flexible(), alignment: .top)]
            : [GridItem(.adaptive(minimum: 380), spacing: Spacing.m, alignment: .top)]
    }

    // MARK: Fleet banner

    private struct FleetCounts {
        var hostsUp = 0
        var hostsTotal = 0
        var hostsFailed = 0
        var containers = ContainerCounts()

        var running: Int { containers.running }
        var unhealthy: Int { containers.unhealthy }
        var attention: Int { containers.attention }
        var stopped: Int { containers.stopped }
    }

    private var counts: FleetCounts {
        var c = FleetCounts(hostsTotal: model.sessions.count)
        for session in model.sessions {
            if session.status.isConnected { c.hostsUp += 1 }
            if case .failed = session.status { c.hostsFailed += 1 }
            c.containers = c.containers + session.containerCounts
        }
        return c
    }

    /// Hero strip: a green "all clear" or amber/red callout, plus the fleet
    /// totals at a glance.
    private var fleetBanner: some View {
        let c = counts
        let issueCount = c.attention + c.hostsFailed
        let allClear = issueCount == 0 && c.hostsUp == c.hostsTotal
        let tint: Color = c.hostsFailed > 0 || c.unhealthy > 0 ? .red : (allClear ? .green : .orange)

        return HStack(spacing: 14) {
            Image(systemName: allClear ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)

            VStack(alignment: .leading, spacing: 2) {
                Text(bannerTitle(counts: c, allClear: allClear))
                    .font(.headline)
                Text(bannerSubtitle(counts: c))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 16)

            HStack(spacing: 0) {
                bannerStat(value: "\(c.hostsUp)/\(c.hostsTotal)", label: String(localized: "Hosts"), tint: c.hostsUp == c.hostsTotal ? .green : .orange)
                bannerStat(value: "\(c.running)", label: String(localized: "tile.running", defaultValue: "Running", comment: "Label under a count of containers"), tint: .green)
                bannerStat(value: "\(c.unhealthy)", label: String(localized: "tile.unhealthy", defaultValue: "Unhealthy", comment: "Label under a count of containers"), tint: c.unhealthy > 0 ? .red : .secondary)
                bannerStat(value: "\(c.stopped)", label: String(localized: "tile.stopped", defaultValue: "Stopped", comment: "Label under a count of containers"), tint: .secondary)
            }
            .fixedSize()
        }
        .padding(Spacing.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: Spacing.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Spacing.cardRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: 1)
        )
    }

    private func bannerTitle(counts c: FleetCounts, allClear: Bool) -> String {
        if allClear { return String(localized: "All Systems Running") }
        if c.hostsFailed > 0 {
            return String(localized: "\(c.hostsFailed) hosts unreachable")
        }
        if c.attention > 0 {
            return String(localized: "\(c.attention) containers need attention")
        }
        return String(localized: "Connecting…")
    }

    private func bannerSubtitle(counts c: FleetCounts) -> String {
        var parts: [String] = []
        if c.hostsFailed > 0 { parts.append(String(localized: "\(c.hostsFailed) connection failed")) }
        if c.unhealthy > 0 { parts.append(String(localized: "\(c.unhealthy) unhealthy")) }
        if parts.isEmpty {
            return CountPhrases.runningAcrossHosts(running: c.running, hosts: c.hostsUp)
        }
        return parts.joined(separator: " · ")
    }

    private func bannerStat(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.title3.monospacedDigit().weight(.semibold))
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 64)
    }

}

// MARK: - Host card

/// One host on the dashboard: live gauges with sparklines while connected,
/// a connect/retry affordance otherwise. The whole card navigates to the
/// host's overview.
private struct HostCard: View {
    var session: HostSession
    let navigate: (UUID, HostSection, DetailSelection?) -> Void

    @State private var isHovered = false

    private var samples: [LoadSample] { session.loadHistory }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            header
            switch session.status {
            case .connected:
                if session.info != nil {
                    metricsRow
                    ratesRow
                    containersSection
                    topContainers
                    quickActions
                    footer
                } else {
                    loadingRow(String(localized: "Loading host info…"))
                }
            case .connecting:
                loadingRow(String(localized: "Connecting…"))
            case .failed(let message):
                failedSection(message)
            case .disconnected:
                disconnectedSection
            }
        }
        .padding(Spacing.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(highlighted: isHovered)
        .contentShape(RoundedRectangle(cornerRadius: Spacing.cardRadius, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .onTapGesture {
            navigate(session.host.id, .overview, nil)
        }
        .contextMenu {
            Button("Overview") { navigate(session.host.id, .overview, nil) }
            Button("Containers") { navigate(session.host.id, .containers, nil) }
            Divider()
            Button {
                Task {
                    await session.disconnect()
                    await session.connect()
                }
            } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Host \(session.host.name), \(session.accessibilityStatus)")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            HostStatusSymbol(session: session)
            Text(session.host.name)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            if let badge = session.host.badgeSystemImage {
                Image(systemName: badge)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if unhealthyCount > 0 {
                badge(String(localized: "\(unhealthyCount) unhealthy"), tint: .red)
            } else if restartingCount > 0 {
                badge(String(localized: "\(restartingCount) restarting"), tint: .orange)
            }
        }
    }

    private func badge(_ text: String, tint: Color) -> some View {
        BadgePill(
            text: text,
            tint: tint,
            font: .caption2.weight(.medium),
            horizontalPadding: 7,
            verticalPadding: 2
        )
    }

    // MARK: Live metrics

    private var metricsRow: some View {
        HStack(alignment: .top, spacing: 12) {
            metricCell(
                title: String(localized: "CPU"),
                value: latest.map { $0.cpuPercent.formatted(.number.precision(.fractionLength(0))) + "%" } ?? "—",
                caption: session.info.map { String(localized: "of \($0.ncpu) CPUs") } ?? "",
                series: samples.map { ($0.date, $0.cpuFraction) },
                tint: .blue
            )
            metricCell(
                title: String(localized: "Memory"),
                value: latest.map { Formatters.bytes($0.memBytes) } ?? "—",
                caption: session.info.map { String(localized: "of \(Formatters.bytes($0.memTotal))") } ?? "",
                series: samples.map { ($0.date, $0.memFraction) },
                tint: .green
            )
        }
    }

    private var latest: LoadSample? { samples.last }

    /// Network and disk rates in one line each, with a small chart.
    private var ratesRow: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            rateCell(
                title: String(localized: "Network"), systemImage: "network",
                value: Formatters.rate(latest?.networkRate ?? 0),
                points: samples.metricPoints(\.networkRate), tint: .purple
            )
            rateCell(
                title: String(localized: "Disk I/O"), systemImage: "internaldrive",
                value: Formatters.rate(latest?.diskRate ?? 0),
                points: samples.metricPoints(\.diskRate), tint: .orange
            )
        }
    }

    private func rateCell(title: String, systemImage: String, value: String, points: [MetricPoint], tint: Color) -> some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(verbatim: value)
                    .font(.callout.monospacedDigit())
            }
            Spacer(minLength: Spacing.xxs)
            Sparkline(points: points, tint: tint, domain: .dynamic(minimum: 1024), lineWidth: 1)
                .frame(width: 64, height: 22)
                .opacity(points.count > 1 ? 1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The three busiest containers, when any run.
    @ViewBuilder
    private var topContainers: some View {
        if session.containerCounts.running > 0 {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text("Top Containers")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TopContainersList(session: session, limit: 3) { id in
                    navigate(session.host.id, .containers, .container(id))
                }
            }
        }
    }

    /// Jumps into the host: the same targets as the context menu, visible.
    private var quickActions: some View {
        HStack(spacing: Spacing.xs) {
            Button {
                navigate(session.host.id, .overview, nil)
            } label: {
                Label("Overview", systemImage: "gauge.with.dots.needle.50percent")
            }
            Button {
                navigate(session.host.id, .containers, nil)
            } label: {
                Label("Containers", systemImage: "shippingbox")
            }
            Button {
                navigate(session.host.id, .images, nil)
            } label: {
                Label("Images", systemImage: "square.stack.3d.up")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
    }

    private func metricCell(
        title: String,
        value: String,
        caption: String,
        series: [(Date, Double)],
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            sparkline(series: series, tint: tint)
            if let summary = MetricSummary(series.map(\.1)), series.count > 1 {
                Text("Peak \(summary.peak.formatted(.percent.precision(.fractionLength(0)))) of capacity")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func sparkline(series: [(Date, Double)], tint: Color) -> some View {
        Chart(Array(series.enumerated()), id: \.offset) { _, point in
            AreaMark(
                x: .value("Time", point.0),
                y: .value("Load", point.1)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(
                LinearGradient(
                    colors: [tint.opacity(0.35), tint.opacity(0.03)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            LineMark(
                x: .value("Time", point.0),
                y: .value("Load", point.1)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(tint)
            .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...1)
        .chartLegend(.hidden)
        .frame(height: 48)
        .accessibilityHidden(true)
        .opacity(series.count > 1 ? 1 : 0.3)
        .overlay {
            if series.count < 2 {
                Text("Collecting…")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Containers breakdown

    private var unhealthyCount: Int { session.containerCounts.unhealthy }

    private var restartingCount: Int { session.containerCounts.restarting }

    private var containersSection: some View {
        let counts = session.containerCounts
        let segments: [(Color, Int)] = [
            (.green, counts.healthy),
            (.red, counts.unhealthy),
            (.yellow, counts.paused),
            (Color.gray.opacity(0.55), counts.stopped)
        ]
        let total = max(segments.reduce(0) { $0 + $1.1 }, 1)

        return VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        if segment.1 > 0 {
                            segment.0
                                .frame(width: max(geo.size.width * CGFloat(segment.1) / CGFloat(total), 2))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            .frame(height: 6)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 3, style: .continuous))

            Text(containersLegend(counts))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func containersLegend(_ counts: ContainerCounts) -> String {
        var parts = [String(localized: "\(counts.running) running")]
        if counts.unhealthy > 0 { parts.append(String(localized: "\(counts.unhealthy) unhealthy")) }
        if counts.paused > 0 { parts.append(String(localized: "\(counts.paused) paused")) }
        parts.append(String(localized: "\(counts.stopped) stopped"))
        return parts.joined(separator: " · ")
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        if let info = session.info {
            Text(footerText(info))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }

    private func footerText(_ info: SystemInfo) -> String {
        var parts: [String] = []
        if !info.serverVersion.isEmpty {
            parts.append(HostKindLabels.engineVersion(session.host, version: info.serverVersion))
        }
        if !info.operatingSystem.isEmpty { parts.append(info.operatingSystem) }
        parts.append(String(localized: "\(info.ncpu) CPU · \(Formatters.bytes(info.memTotal))"))
        return parts.joined(separator: " · ")
    }

    // MARK: Non-connected states

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 18)
    }

    private func failedSection(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            Button("Retry") {
                Task { await session.connect() }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 6)
    }

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.dockerNotInstalled ? LocalizedStringKey("Docker is not installed on this Mac.") : "Disconnected")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(session.dockerNotInstalled ? LocalizedStringKey("Check Again") : "Connect") {
                Task { await session.connect() }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 6)
    }
}
