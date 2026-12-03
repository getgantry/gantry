<!-- STE deviation: spec-kit template headings, task format, product names, API paths and CLI flags stay verbatim. -->
# Tasks: Undo a Remove

**Input**: `/specs/023-undo-delete/`

## AppCore

- [x] T001 [US1] `PendingRemoval` and `PendingRemovalQueue` with an injected clock in `Packages/AppCore/Sources/AppCore/PendingRemoval.swift`
- [x] T002 [US3] `PendingRemovalPolicy.items(for:containers:images:)`: containers not running, images unused with at most one tag, volumes not mounted, networks
- [x] T003 [US2] `HostSession.deferrableRemoval(_:)` and `HostSession.performRemoval(_:)` (single path for one item, bulk operation for several)
- [x] T004 [US4] `commitAll(timeout:)` for the quit, and `AppModel.pendingRemovals`
- [x] T005 Tests for T001–T004 in `Packages/AppCore/Tests/AppCoreTests/PendingRemovalTests.swift` with a manual clock

## App

- [x] T006 [US1] `RemovalDeferral` in `DestructiveConfirmation`: no dialog, Touch ID, schedule, selection, undo and redo with the window `UndoManager`
- [x] T007 [US2] `bulkRemoveConfirmation` and the image list use the deferral; the four lists filter the hidden items
- [x] T008 [US1] `PendingRemovalToast` in `ContentView` with an accessibility announcement
- [x] T009 [US4] Run the waiting removes on main window close and at quit (`applicationShouldTerminate`, 10 s at most)
- [x] T010 [US4] Setting "Allow Undo after a remove" in Settings > General
- [x] T011 Strings in the App catalog in 28 languages; `scripts/check-localization.py` shows 0 problems

## Checks

- [x] T012 `swift test` in AppCore
- [x] T013 Debug build of the app with `xcodebuild`
- [x] T014 Live on Apple `container` 1.7.1: remove and undo a stopped container (item stays), remove and wait (item gone)
- [x] T015 Live on a Docker host (nettop): the same as T014 (single item; a bulk selection cannot be set by link, so the bulk path is checked by `waitedRemoveUsesThePlainPathForOneItemAndBulkForSeveral` only)
- [x] T016 UI check through `scripts/gantry-ctl` and the new `debug/action?name=delete|undo|redo` link: the toast, the hidden item, Undo, Redo, quit with a waiting remove
- [x] T017 Click checks: the Undo button of the toast, the Edit menu item name, the Settings toggle off. Open: the screen was locked during the run, so no clicks were possible.
  - GUI check 2026-12-03, gui-checks/shots/023/01-toast.png to 07-setting-off-confirm.png: toast Undo, Edit menu Undo and Cmd+Z, bulk remove, setting off gives the confirmation.
