import SwiftUI
import AppCore

/// One confirmation for every remove, delete and service stop: the impact
/// text, a Force button where the engine has one, Touch ID when it is on in
/// Settings, and the Delete key to start it.
struct DestructiveConfirmation: ViewModifier {
    @Binding var action: DestructiveAction?
    /// Builds the action for the Delete key from the current selection.
    let onDelete: (() -> DestructiveAction?)?
    let perform: @MainActor (DestructiveAction, _ force: Bool) async -> Void
    /// Set on the lists whose removes can wait for an undo (spec 023).
    var deferral: RemovalDeferral?

    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @AppStorage(PendingRemovalQueue.preferenceKey) private var undoableRemovals = true

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                action.map(DestructiveActionText.title) ?? "",
                isPresented: dialogPresented,
                titleVisibility: .visible,
                presenting: action
            ) { action in
                buttons(for: action)
            } message: { action in
                Text(DestructiveActionText.message(action))
            }
            .modifier(DeleteCommand(handler: onDelete.map { make in { self.action = make() } }))
            .onChange(of: action?.id) {
                guard let action, let items = deferredItems(action) else { return }
                self.action = nil
                schedule(action, items: items)
            }
    }

    /// The dialog shows only for an action that cannot wait for an undo.
    private var dialogPresented: Binding<Bool> {
        Binding(
            get: { action.map { deferredItems($0) == nil } ?? false },
            set: { if !$0 { action = nil } }
        )
    }

    private func deferredItems(_ action: DestructiveAction) -> [BulkItem]? {
        guard undoableRemovals, let deferral else { return nil }
        return deferral.session.deferrableRemoval(action)
    }

    /// Touch ID when it is on, then the item hides and waits.
    private func schedule(_ action: DestructiveAction, items: [BulkItem]) {
        guard let deferral else { return }
        let queue = model.pendingRemovals
        let undoManager = undoManager
        Task { @MainActor in
            guard await BiometricGate.confirm(DestructiveActionText.reason(action)) else { return }
            UndoableRemovals.schedule(items, on: deferral, queue: queue, undoManager: undoManager)
        }
    }

    @ViewBuilder
    private func buttons(for action: DestructiveAction) -> some View {
        Button(DestructiveActionText.confirmLabel(action), role: .destructive) {
            run(action, force: false)
        }
        if action.forceAvailable {
            Button(DestructiveActionText.forceLabel(action), role: .destructive) {
                run(action, force: true)
            }
        }
        Button(String(localized: "Cancel"), role: .cancel) {}
    }

    private func run(_ action: DestructiveAction, force: Bool) {
        self.action = nil
        Task { @MainActor in
            if action.isGated {
                guard await BiometricGate.confirm(DestructiveActionText.reason(action)) else { return }
            }
            await perform(action, force)
        }
    }
}

/// Adds `onDeleteCommand` only when there is a handler, so a list without
/// a selection keeps its Delete menu item disabled.
private struct DeleteCommand: ViewModifier {
    let handler: (() -> Void)?

    func body(content: Content) -> some View {
        if let handler {
            #if DEBUG
            content.onDeleteCommand(perform: handler)
                .focusedValue(\.removeSelection, RemoveSelectionAction(perform: handler))
                .onReceive(NotificationCenter.default.publisher(for: .gantryDebugDelete)) { _ in handler() }
            #else
            content.onDeleteCommand(perform: handler)
                .focusedValue(\.removeSelection, RemoveSelectionAction(perform: handler))
            #endif
        } else {
            content
        }
    }
}

/// The remove action of the list that has focus. A list does not get
/// Command-Delete as a key press, so Edit > Remove takes it.
struct RemoveSelectionAction {
    let perform: () -> Void
}

extension FocusedValues {
    @Entry var removeSelection: RemoveSelectionAction?
}

/// Edit > Remove (Command-Delete), as in Finder and Mail. The item is off
/// while no list with a remove action has focus, so a text field keeps
/// Command-Delete for its text.
struct RemoveSelectionCommands: Commands {
    @FocusedValue(\.removeSelection) private var removeSelection

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("Remove") { removeSelection?.perform() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(removeSelection == nil)
        }
    }
}

extension View {
    /// Presents `action` with the shared destructive confirmation.
    func destructiveConfirmation(
        _ action: Binding<DestructiveAction?>,
        onDelete: (() -> DestructiveAction?)? = nil,
        deferral: RemovalDeferral? = nil,
        perform: @escaping @MainActor (DestructiveAction, _ force: Bool) async -> Void
    ) -> some View {
        modifier(DestructiveConfirmation(action: action, onDelete: onDelete, perform: perform, deferral: deferral))
    }
}
