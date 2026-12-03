import SwiftUI
import AppCore
import DockerKit

/// The local domain of a container in its list row: a small link that opens
/// in the default browser.
struct LocalDomainRowLink: View {
    let url: URL

    var body: some View {
        Link(destination: url) {
            Label {
                Text(verbatim: url.host() ?? url.absoluteString)
            } icon: {
                Image(systemName: "globe")
            }
            .labelStyle(.titleAndIcon)
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .help(Text(verbatim: url.absoluteString))
        .accessibilityLabel(Text("Open \(url.absoluteString)"))
    }
}

/// The "Local Domain" block of the container Overview: the link, a copy
/// button, the other names, or the name that another container owns.
struct LocalDomainSection: View {
    @Environment(AppModel.self) private var model
    let session: HostSession
    let container: ContainerSummary

    private var domains: LocalDomainsController { model.localDomains }

    var body: some View {
        let url = domains.url(for: container, in: session)
        let conflict = domains.conflict(for: container, in: session)
        if url != nil || conflict != nil {
            DetailSection("Local Domain") {
                if let url { linkRow(url) }
                if let conflict {
                    Label {
                        Text("Another container already uses \(conflict).")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func linkRow(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Link(url.absoluteString, destination: url)
                    .font(.callout.monospaced())
                Button {
                    copyToPasteboard(url.absoluteString)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy")
                .accessibilityLabel(Text("Copy URL"))
            }
            otherNames(primary: url.host())
        }
    }

    @ViewBuilder
    private func otherNames(primary: String?) -> some View {
        let others = domains.table.hosts(for: domains.key(for: container, in: session))
            .filter { $0 != primary }
        ForEach(others, id: \.self) { host in
            if let url = domains.url(forHost: host) {
                Link(url.absoluteString, destination: url)
                    .font(.caption.monospaced())
            }
        }
    }
}
