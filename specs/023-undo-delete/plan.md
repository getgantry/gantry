<!-- STE deviation: spec-kit template headings, task format, product names, API paths and CLI flags stay verbatim. -->
# Implementation Plan: Undo a Remove

**Branch**: `feat/undo-delete` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary

AppCore gets `PendingRemoval.swift`:

- `PendingRemoval`: one waiting remove (id, host id, `BulkResource`, `[BulkItem]`, state
  `waiting` or `running`).
- `PendingRemovalQueue` (`@MainActor`, `@Observable`): `schedule`, `cancel`, `commit`,
  `commitAll`, `commitAll(timeout:)`, `hiddenIDs(host:resource:)` and `latest`. Each entry
  has a timer task that sleeps on an injected `Clock<Duration>` (default
  `ContinuousClock`, delay 6 s). The work of a remove is a closure that the caller gives.
- `PendingRemovalPolicy.items(for:containers:images:)`: the items of a
  `DestructiveAction` that can wait, or nil when the remove must keep the confirmation
  (spec, User Story 3).
- `HostSession.deferrableRemoval(_:)` and `HostSession.performRemoval(_:)`: the policy
  with the session lists, and the real remove (one item: the single path; several items:
  `runBulk(.remove(force: false))` and a wait for the operation).

`AppModel` owns one `PendingRemovalQueue` (`pendingRemovals`).

The app:

- `DestructiveConfirmation` gets an optional `RemovalDeferral` (session, resource,
  selection). When the setting is on and the policy gives items, the dialog does not show.
  The modifier asks for Touch ID (when it is on), schedules the remove, drops the items
  from the selection and registers undo and redo with the window's `UndoManager`.
- `bulkRemoveConfirmation` passes the deferral. The image list moves to it.
- `PendingRemovalToast` at the bottom of `ContentView`: "Removed %@" and Undo.
- The lists of the four sections filter out `hiddenIDs`.
- `ContentView.liveDetailIDs` treats hidden items as gone, so the selection drops them.
- Debug link `debug/action?name=delete|undo|redo` for live checks without a key window.
- `ContentView.onDisappear` runs `commitAll()`. `AppDelegate.applicationShouldTerminate`
  returns `.terminateLater` while removes wait and replies after `commitAll(timeout: 10 s)`.
- Settings > General: toggle "Allow Undo after a remove" (`PendingRemovalQueue.preferenceKey`,
  default on).

## Constitution Check

- Principle I: a toast in a capsule with a material background at the bottom of the window,
  as in Mail and Finder. Edit > Undo shows "Undo Remove web-1".
- Principle II: the queue, the timing and the policy are in AppCore. Tests use a manual
  clock, so they do not wait. Views only call the queue.
- Principle III: no new tool. Docker and Apple hosts use the same remove calls as today.
- Principle IV: **deviation, justified.** The principle asks for the shared confirmation on
  every destructive action. An eligible remove now shows no dialog; the 6 s undo window
  replaces it. Gantry sends nothing to the host before the wait ends, so an undo loses
  nothing. Touch ID still runs when the user turned it on. Every remove that stops a
  container, needs Force or touches an item in use keeps the dialog. The setting gives back
  the dialog for all removes. The owner decides in the PR review whether the constitution
  gets a PATCH note for this.
- Principle V: the new strings are in the App catalog in 28 languages.

## Decisions

- **Quit runs the removes** instead of a cancel: the toast told the user "Removed", so a
  quit must not bring the items back. A remove that does not end in 10 s is cancelled; its
  item stays on the host, which is the safe side.
- **Window close runs the removes**: Gantry has one main window and the queue belongs to the
  app.
- **Word**: "Removed", the same word as the menu item "Remove…".
