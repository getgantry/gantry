---

description: "Task list for the polish fixes of the 0.31 features"
---

<!-- STE deviation: spec-kit template headings, task format, product names, CLI flags and paths stay verbatim. -->
# Tasks: Polish Fixes for the 0.31 Features

**Input**: Design documents from `/specs/033-polish-0-31/`

**Prerequisites**: plan.md, spec.md

**Tests**: Required for the logic in AppCore (constitution principle II). The view fixes get live checks.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: The user story of the task (US1 to US7)

## Phase 1: Setup <!-- slop: spec-kit template heading -->

- [x] T001 Create the branch `fix/polish-0-31` from origin/main and build the Debug app into /Volumes/SanDisk2Tb/builds/gantry-031/polish/DerivedData

## Phase 2: User Story 1 - The container detail fits the window (P1)

- [x] T002 [P] [US1] Add `TabOverflow` in Packages/AppCore/Sources/AppCore/TabOverflow.swift with tests in Packages/AppCore/Tests/AppCoreTests/TabOverflowTests.swift
- [x] T003 [US1] Add `ContainerDetailTabBar` (ViewThatFits: all tabs, all but 2, 4 tabs; More menu) in App/Views/Containers/ContainerDetailTabBar.swift and use it in App/Views/Containers/ContainerDetailView.swift; add the key "More Sections" with all translations to App/Localizable.xcstrings
- [x] T004 [US1] Live check: Checkpoints tab of a container on an experimental dind host at 1160 pt, light and dark; select Checkpoints and Inspect from the menu (SC-001)
  - 2026-12-03 with `gantry-ctl` on an experimental dind host (container `ck-test`): at 1160 pt the bar shows 5 tabs and a menu titled "Checkpoints", nothing is cut, light and dark (polish/shots/01-min-light-checkpoints.png, 01-min-dark-checkpoints.png). At 1700 pt all 9 tabs and no menu (04-wide-dark-logs.png). The selection from the menu by click is not checked: the screen was locked.

## Phase 3: User Story 2 - A local domain follows a container that runs again (P1)

- [x] T005 [P] [US2] Add `LocalDomainAddressTracker` in Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainAddressTracker.swift with tests in LocalDomainAddressTrackerTests.swift
- [x] T006 [US2] Use the tracker in `LocalDomainsController.candidate(for:in:)` and refresh after an inspect; add `Reresolve` to `LocalDomainProxy` and `reresolve(hostHeader:)` to the controller; tests `deadUpstreamIsResolvedAgain` and `sameUpstreamAfterResolveGives502` in LocalDomainProxyTests.swift
- [x] T007 [US2] Live check: Apple container `gui-web` with `gantry.http-port=80`, remove and run again with the same name, load `http://gui-web.gantry.localhost/` (SC-002)
  - 2026-12-03: `g33-web` removed and run again with the same name (IP .81 to .83). The first request got the new container after about 5 s (connect timeout to the old IP, then a new inspect). A second rerun (.84): after 10 s without requests the route already pointed to the new IP and answered in 0.02 s.

## Phase 4: User Story 3 - The migrate assistant can be closed (P2)

- [x] T008 [P] [US3] Add Cancel with `.cancelAction` to the footer of App/Views/Migration/MigrationAssistantSheet.swift; use `macwindow` for the app evidence in App/Views/Migration/MigrationHostsStep.swift
- [x] T009 [US3] Live check: Escape on step 1 and step 2 closes the sheet; snapshot step 1 (SC-003)
  - GUI check 2026-12-03, polish/shots/09-migrate-step1.png, 09-migrate-step2.png. Escape closes the sheet on step 1 and on step 2. A click on Cancel closes it too. Nothing changed.

## Phase 5: User Story 4 - A folder on the Dock icon opens in the open window (P2)

- [x] T010 [P] [US4] In App/Views/ContentView.swift, act on `gantryOpenDevContainer`, `gantryOpenComposeFile`, `gantryOpenDockerfile` and `gantryShowMigration` only in the target window (`isOpenTarget`) and take the URL from the pending buffer; add `handlesExternalEvents` to the main view and `handlesExternalEvents(matching: [])` to each `WindowGroup` in App/GantryApp.swift
- [x] T011 [US4] Live check: one main window open, `open -a <Debug app> <folder with .devcontainer>`, count the main windows and see the sheet (SC-004)
  - 2026-12-03 with `open -a <Debug app> <folder>` (the Apple Event of a Dock drop): before the fix a third main window opened. After the fix the window list is the same and one sheet shows in the front window. A cold launch that restores two windows also shows one sheet. A real drag onto the Dock icon is not checked: the screen was locked.

## Phase 6: User Story 5 - Command-Delete removes the selection (P3)

- [x] T012 [P] [US5] Add Edit > Remove with `.keyboardShortcut(.delete, modifiers: .command)` (`RemoveSelectionCommands`). It calls the remove action of the focused list through the focused value `removeSelection`, which `DeleteCommand` sets in App/Views/Shared/DestructiveConfirmation.swift. The first fix with `onKeyPress(.delete)` did not get the key from the list.
- [x] T013 [US5] Live check: select a test container, press Command-Delete, see the undo toast; Undo restores it
  - GUI check 2026-12-03, polish/shots/13-cmd-delete-running.png, 13-cmd-delete-undo.png, 13-cmd-delete-after-undo.png. Real key events (System Events, key code 51 with Command). On the running `g33-del`, Command-Delete opens the same remove alert as Delete. On the stopped `g33-del`, it shows "Removed g33-del" with Undo, and Undo puts the row back. In the search field, Command-Delete clears the text, Edit > Remove is off, and nothing is removed.
  - The first fix with `onKeyPress(.delete)` failed this check: the list did not get the key.

## Phase 7: User Story 6 - A memory limit works on a container without limits (P2)

- [x] T014 [P] [US6] Send `MemorySwap = -1` in `ContainerResourceForm.dockerUpdate()` (Packages/AppCore/Sources/AppCore/ContainerResourceForm.swift) with tests in ContainerResourcesTests.swift
- [x] T015 [US6] Live check on nettop: a test container without limits, `POST /containers/{id}/update` with the body of the form (Memory 512m, MemorySwap -1), inspect, no restart; remove the container (SC-005)
  - 2026-12-03 on nettop (Docker 29.6.2), container `g33-memswap` without limits: `{"Memory":536870912}` gives the memoryswap error; `{"Memory":536870912,"MemorySwap":-1}` works, Memory 536870912, MemorySwap -1, StartedAt unchanged. Container removed.

## Phase 8: User Story 7 - The volume Created time updates (P3)

- [x] T016 [P] [US7] Add `RelativeTimeTicks` in Packages/AppCore/Sources/AppCore/RelativeTimeTicks.swift with tests; add `RelativeTimeSchedule` in App/Views/Shared/RelativeTimeSchedule.swift and wrap the volume facts in App/Views/Volumes/VolumeListView.swift in a `TimelineView`
- [x] T017 [US7] Live check: snapshot a new volume detail twice, 10 s apart; the Created time changes
  - 2026-12-03: volume `g33-vol` on the Apple host, "Created 47 seconds ago", 10 s later "57 seconds ago" (polish/shots/07-volume-a.png, 07-volume-b.png).

## Phase 9: Ticks in the 0.31 specs

- [x] T018 Tick the tasks that the GUI checks passed (023 T017, 024 T018, 025 T021, 027 T021, 029 T018, 028 T019, 030 T021, 031 T022, 026 T020, 022 T022, 032 T015 to T017, 018 T021, 021 T018) with the note "GUI check 2026-12-03, gui-checks/shots/..."; add the reason to the open ones (025 T019, 019 T021, 031 T021, 032 T018, 013 T028)
  - Done. 15 tasks have the note. 031 T022 is ticked after T004. Each open task has its reason. The status lines of specs 018 to 032 are updated.

## Phase 10: Polish

- [x] T019 Run `swift test` for AppCore with `--scratch-path /Volumes/SanDisk2Tb/builds/gantry-031/polish/AppCore` and `scripts/check-localization.py`
  - Done: `swift test` for AppCore, 1259 tests pass; `scripts/check-localization.py` reports 0 problems.
- [x] T020 Remove the test containers, volumes and the Debug app process on this Mac and on nettop
  - Removed g33-web, g33-tmp, g33-dind (with ck-test), the volume g33-vol, the image docker:28-dind, the test folder and the `localDomains.*` defaults keys; g33-memswap on nettop. The Debug app is stopped.
- [x] T021 Open the pull request `fix: polish the 0.31 features after the gui checks` and get a green CI
  - PR #102. All 14 checks pass (build, unit tests, CodeQL, SonarCloud, localization). Not merged.

## Dependencies

- T002 before T003; T005 before T006.
- T001 (the build) before each live check.
- T004 before the tick of 031 T022 in T018.
- The user stories are independent of each other.
