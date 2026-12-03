import Foundation

/// Decides when the local domains feature inspects an Apple container for its
/// IP. The Apple container ID is its name, so a container that is removed and
/// run again keeps its key; its creation time tells the two apart.
struct LocalDomainAddressTracker {
    private var inspected: [LocalDomainContainerKey: Int64] = [:]

    /// The IP to route to, and whether to inspect the container now. The
    /// cached IP is used only when it came from an inspect of this container.
    mutating func resolve(
        _ key: LocalDomainContainerKey, created: Int64, cachedIP: String?
    ) -> (ip: String?, inspect: Bool) {
        if inspected[key] == created { return (cachedIP, false) }
        inspected[key] = created
        return (nil, true)
    }

    /// An inspect after a failed connect: its IP is the newest one.
    mutating func markInspected(_ key: LocalDomainContainerKey, created: Int64) {
        inspected[key] = created
    }

    mutating func keep(only keys: Set<LocalDomainContainerKey>) {
        inspected = inspected.filter { keys.contains($0.key) }
    }
}
