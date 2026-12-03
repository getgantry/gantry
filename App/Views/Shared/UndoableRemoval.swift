import SwiftUI
import AppCore

/// Where a remove that can wait goes (spec 023): the host and the list.
/// The selection drops the hidden items in `ContentView.liveDetailIDs`.
struct RemovalDeferral {
    let session: HostSession
    let resource: BulkResource
}

/// Puts removes in the app's undo queue and registers undo and redo with the
/// window's undo manager.
@MainActor
enum UndoableRemovals {
    /// One undo target per waiting remove, so that a finished remove can
    /// take its entry out of Edit > Undo.
    final class Token {
        var removalID: UUID?
    }

    /// The token of each waiting remove, for the Undo button of the toast.
    private static var tokens: [UUID: Token] = [:]
    /// `UndoManager` does not retain its targets: keep each token while an
    /// undo or redo entry can still call it.
    private static var retained: [ObjectIdentifier: Token] = [:]

    static func schedule(
        _ items: [BulkItem], on deferral: RemovalDeferral, queue: PendingRemovalQueue, undoManager: UndoManager?
    ) {
        let token = Token()
        let session = deferral.session
        let id = queue.schedule(hostID: session.id, resource: deferral.resource, items: items) { [weak session] removal in
            release(token, undoManager: undoManager)
            await session?.performRemoval(removal)
        }
        token.removalID = id
        tokens[id] = token
        guard let undoManager, let removal = queue.entries.first(where: { $0.id == id }) else { return }
        retained[ObjectIdentifier(token)] = token
        undoManager.registerUndo(withTarget: token) { token in
            MainActor.assumeIsolated { undo(token, items: items, deferral: deferral, queue: queue, undoManager: undoManager) }
        }
        undoManager.setActionName(actionName(removal))
    }

    /// Edit > Undo: cancels the remove and registers the redo, which
    /// schedules the remove again with a new token.
    private static func undo(
        _ token: Token, items: [BulkItem], deferral: RemovalDeferral, queue: PendingRemovalQueue, undoManager: UndoManager
    ) {
        guard let id = token.removalID, let removal = queue.entries.first(where: { $0.id == id }),
              queue.cancel(id) else { return }
        tokens[id] = nil
        // Inside an undo, this registration is the redo.
        undoManager.registerUndo(withTarget: token) { token in
            MainActor.assumeIsolated {
                retained[ObjectIdentifier(token)] = nil
                schedule(items, on: deferral, queue: queue, undoManager: undoManager)
            }
        }
        undoManager.setActionName(actionName(removal))
    }

    /// Undoes a waiting remove from the toast. False when it already runs.
    @discardableResult
    static func cancel(_ id: UUID, queue: PendingRemovalQueue, undoManager: UndoManager?) -> Bool {
        guard queue.cancel(id) else { return false }
        if let token = tokens[id] { release(token, undoManager: undoManager) }
        return true
    }

    /// Takes the token's entries out of Edit > Undo and Redo, then frees it.
    private static func release(_ token: Token, undoManager: UndoManager?) {
        undoManager?.removeAllActions(withTarget: token)
        if let id = token.removalID { tokens[id] = nil }
        retained[ObjectIdentifier(token)] = nil
    }

    private static func actionName(_ removal: PendingRemoval) -> String {
        String(localized: "Remove \(removal.subject)")
    }
}

/// The toast at the bottom of the window while a remove waits: what was
/// removed and an Undo button.
struct PendingRemovalToast: View {
    let queue: PendingRemovalQueue
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        ZStack {
            if let removal = queue.latest {
                toast(removal)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: queue.latest?.id)
        .onChange(of: queue.latest?.id) { _, id in
            guard id != nil, let removal = queue.latest else { return }
            AccessibilityNotification.Announcement(message(removal)).post()
        }
    }

    private func message(_ removal: PendingRemoval) -> String {
        String(localized: "Removed \(removal.subject)") // i18n: not-a-count
    }

    private func toast(_ removal: PendingRemoval) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message(removal))
                .lineLimit(1)
            Button("Undo") {
                UndoableRemovals.cancel(removal.id, queue: queue, undoManager: undoManager)
            }
            .help("Undo the remove")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(in: .capsule)
        .padding(.bottom, 24)
        .accessibilityElement(children: .contain)
    }
}
