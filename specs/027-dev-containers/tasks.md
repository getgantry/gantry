<!-- STE deviation: spec-kit template headings, task format, product names, JSON keys and CLI flags stay verbatim. -->
# Tasks: Open a Folder as a Dev Container

**Input**: `/specs/027-dev-containers/`

## AppCore

- [x] T001 [US1] `JSONC` comment and trailing-comma stripper with line numbers in errors, in `Packages/AppCore/Sources/AppCore/DevContainer/JSONC.swift`
- [x] T002 [US1] `DevContainerConfig` and `DevContainerCommand` (string, array, object) with the list of keys that Gantry does not use
- [x] T003 [US1] `DevContainerLocator` (FR-001) behind the `DevContainerFileSystem` protocol
- [x] T004 [US2] `DevContainerVariables` (`localWorkspaceFolder`, `localEnv`, `containerWorkspaceFolder`, basenames, `containerEnv` in the shell)
- [x] T005 [US2] `RunCommandParser.parseOptions(_:)` for `runArgs`, with tests
- [x] T006 [US2] `DevContainerPlan`: recipe, build spec, ports, mounts, workspace mount, keep-alive command, labels, lifecycle steps and notes
- [x] T007 [US2] `DevContainerRunner` and `DevContainerEngine`, and the `HostSession` conformance with a streaming exec
- [x] T008 [US3] `DevContainerLinks.vscodeURL` (attached-container URI)
- [x] T009 Unit tests with fixtures from `devcontainers/templates` and `devcontainers/cli` in `Packages/AppCore/Tests/AppCoreTests/DevContainer*Tests.swift`

## App

- [x] T010 [US1] File > Open Dev Container… (⇧⌘O), the folder drop on the window and the `public.folder` document type for the Dock icon
- [x] T011 [US2] `DevContainerSheet` and `DevContainerModel`, with the host picker (Apple and local Docker hosts), the notes, Start and the log. `OperationKind.devContainer` in Activity
- [x] T012 [US3] Open in VS Code (Docker hosts), Open Terminal and the Apple note
- [x] T013 Strings in the catalogs in 28 languages. `scripts/check-localization.py` shows 0 problems
- [x] T014 Debug link `debug/devcontainer?path=…` in `AppLink` and `docs/automation.md`

## Checks

- [x] T015 `swift test` for AppCore (1041 tests, live suites skipped)
- [x] T016 Debug build of the app with `xcodebuild`
- [x] T017 Live: the "image" example on this Mac (Apple `container` 1.7.1). Post-create output, `containerEnv` and `remoteEnv` in the log. A second start reuses the container. A failing command gives its exit code (`LiveDevContainerTests`, `GANTRY_DEVC_LIVE=1`)
- [x] T018 Live: a `build.dockerfile` example with `build.args` on this Mac
- [ ] T019 Live: local Docker host. Open: this Mac has no Docker. The Docker path of the runner (create, labels, exec output, `remoteEnv`, reuse) passed on nettop (Docker 29.6.2) over SSH with the project folder on nettop (`LiveDevContainerDockerTests`). The check did not open "Open in VS Code". VS Code on this Mac cannot reach that engine
- [x] T020 Live UI check through `scripts/gantry-ctl` and `debug/devcontainer` on an Apple host: the sheet before Start, after Start, after a second Start (reuse), light and dark mode. The operation shows in `debug/activity`. Screenshots are in `/Volumes/SanDisk2Tb/builds/gantry-031/devcontainers/shots/`
- [x] T021 Live: menu item, folder drop on the window and the Dock icon, and the Open Terminal button. Open: the screen stayed locked during the run. Clicks and drags need an unlocked screen
  - GUI check 2026-12-03, gui-checks/shots/027/01-open-panel.png to 07-dock-drop.png: menu item and Shift+Cmd+O, Start, Open Terminal, folder drop on the window. The Dock drop opened a second window; spec 033 fixes it.
