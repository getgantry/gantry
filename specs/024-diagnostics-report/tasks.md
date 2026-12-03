<!-- STE deviation: spec-kit template headings, task format, product names, Swift names, CLI flags and paths stay verbatim. -->
# Tasks: Diagnostics Report

**Input**: `/specs/024-diagnostics-report/`

## Phase 1: Foundational <!-- slop: spec-kit template heading -->

- [x] T001 Add `DiagnosticsSnapshot` (app, system, hosts with kind and reachability, Apple and Docker sections, log entries, operations) in `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsSnapshot.swift`
- [x] T002 [P] Add `StoredZip` (stored entries, CRC-32, DOS date) in `Packages/AppCore/Sources/AppCore/Diagnostics/StoredZip.swift`

## Phase 2: User Story 2 - Redaction (P1)

- [x] T003 [US2] Add `DiagnosticsRedactor`: env values and secret keys, secret labels, token patterns (GitHub, `sk-`, Slack, AWS, JWT, Bearer, private key blocks, URL credentials), host names and SSH users as aliases, home folder user, IP addresses as an option (loopback stays) in `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsRedactor.swift`
- [x] T004 [US2] Unit tests for every pattern of User Story 2 in `Packages/AppCore/Tests/AppCoreTests/DiagnosticsTests.swift`

## Phase 3: User Story 1 - Collect, preview and save (P1)

- [x] T005 [US1] Add `DiagnosticsReport.make(snapshot:options:)`: the files `summary.md`, `hosts/<alias>.txt`, `gantry-log.txt`, `activity.txt`, all redacted; and `zipData()` in `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsReport.swift`
- [x] T006 [US1] Add `DiagnosticsProbes` (protocol) with the live form (`container --version`, `system status`, `system df`, kernel, builder, TCP check of the SSH port, `log show` of the Gantry subsystem, `hw.model`), and `DiagnosticsCollector` with a 10-second limit per host in `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsCollector.swift` and `LiveDiagnosticsProbes.swift`
- [x] T007 [US1] Tests: report files from a fixture snapshot, newest 20 operations, unreachable host, no hosts, zip readable by `unzip`, collector with fake probes and a slow host, `log show` parser with real lines
- [x] T008 [US1] Add `DiagnosticsSheet` (progress, file list, text preview, options, Save…) in `App/Views/Diagnostics/DiagnosticsSheet.swift`
- [x] T009 [US1] Add Help > "Create Diagnostics Report…" (`App/GantryApp.swift`) and present the sheet from `App/Views/ContentView.swift`

## Phase 4: User Story 3 - GitHub issue text (P2)

- [x] T010 [US3] Add the summary (at most 40 lines) and `issueURL()` (at most 7000 characters) to `DiagnosticsReport`, with tests
- [x] T011 [US3] Add "Copy Summary" and "Report an Issue" to `DiagnosticsSheet`

## Phase 5: User Story 4 - Debug link (P3)

- [x] T012 [US4] Parse `debug/diagnostics?path=&hostnames=&ips=` in `Packages/AppCore/Sources/AppCore/AppLink.swift`, with tests
- [x] T013 [US4] Run the link in `App/AppLinks/AppLinkHandler.swift`; document it in `docs/automation.md`

## Phase 6: Polish

- [x] T014 Add the new strings in 28 languages to `App/Localizable.xcstrings` and the AppCore catalog; `python3 scripts/check-localization.py` shows 0 problems
- [x] T015 Run the AppCore test suite; build the app
- [x] T016 Live check on this Mac: the link writes a zip with the Apple host file (apple/container 1.7.1) in 8 seconds (SC-001). SC-003: a search of the files for the SSH host, the SSH user, the login name and the computer name finds nothing. With `hostnames=1&ips=mask` the SSH host name shows and the user stays masked
- [x] T017 Live check with the SSH Docker host `nettop.local` (Docker 29.6.2): the host file holds `/version`, the `/info` summary, the disk use and "TCP port 22: open"
- [x] T018 Check the sheet in a running Debug build: file list, preview, options, Copy Summary, Report an Issue, Save…. Partly done: `debug/diagnostics?path=<file>.png` draws the sheet with a real report (file list, preview, options, buttons). Open: the Help menu item and the clicks. The screen stayed locked during this work
  - GUI check 2026-12-03, gui-checks/shots/024/01-help-menu.png to 07-new-issue-safari.png: Help menu, file list, preview, host names, Copy Summary, Save (zip with 5 files), Report an Issue.
