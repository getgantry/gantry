<!-- STE deviation: spec-kit template headings, task format, Apple API names, Swift names and paths stay verbatim. -->
# Tasks: Liquid Glass Pass for the Xcode 27 SDK

**Input**: `/specs/032-liquid-glass-27/`

**Tests**: The change is in views only. Thus this feature adds no unit tests. The package test suites and the app build show that the rest stays the same.

## Phase 1: Setup

- [x] T001 Build the Debug app of `origin/main` and take the before snapshots (light and dark) of each main section into `/Volumes/SanDisk2Tb/builds/gantry-031/liquid-glass/shots/before/`
- [x] T002 Audit every window, sheet, toolbar, sidebar, inspector, palette, menu bar extra and widget for materials, `.bar` fills and custom backgrounds; write the table in plan.md

## Phase 2: Foundational

- [x] T003 Add `View.floatingGlass(in:)` and `ToolbarContent.toolbarPriority(_:)` (gate `#available(macOS 26.1, *)`) in `App/Views/Shared/GlassChrome.swift`

## Phase 3: User Story 1 - Floating chrome (P1)

- [x] T004 [P] [US1] Use `floatingGlass` for the transfer capsules in `App/Views/Containers/FilesView.swift` and `App/Views/Hosts/HostFilesView.swift`
- [x] T005 [P] [US1] Use `floatingGlass` for the cluster load capsule in `App/Views/Images/ImageListView.swift` and the status badge in `App/Views/Images/BuildImageSheet.swift`
- [x] T006 [P] [US1] Use `floatingGlass` for the connect and reconnect overlays in `App/Views/Shared/TerminalPane.swift` and the drop hint in `App/Views/ContentView.swift`

## Phase 4: User Story 2 - No double backgrounds (P1)

- [x] T007 [US2] Move the sidebar Add Host row to `safeAreaBar` with no `.bar` fill and no divider in `App/Views/ContentView.swift`
- [x] T008 [US2] Move the Images storage line to `safeAreaBar` with no `.bar` fill in `App/Views/Images/ImageListView.swift`

## Phase 5: User Story 3 - Toolbar priority (P2)

- [x] T009 [US3] Give the primary action and the bulk menu `.high` and Refresh, Filter, Sort and More `.low` in Containers, Images, Volumes and Networks

## Phase 6: User Story 4 - Content stays content (P3)

- [x] T010 [US4] Use `cardBackground()` for the chart cards in `App/Views/Containers/StatsView.swift`

## Phase 7: Polish

- [x] T020 [US5] Stack the empty state buttons with `ViewThatFits` and keep full titles in `App/Views/Shared/ListEmptyState.swift`
- [x] T011 Check that no `.regularMaterial`, `.thinMaterial` or `.bar` background is left in `App/Views` without a reason in plan.md
- [x] T012 Run the AppCore, DockerKit, SSHKit, GantryMCP and GantryShared tests with `--scratch-path` on the external disk
- [x] T013 Build the Debug app with `-derivedDataPath /Volumes/SanDisk2Tb/builds/gantry-031/liquid-glass/DerivedData`
- [x] T014 Take the after snapshots of the same sections into `/Volumes/SanDisk2Tb/builds/gantry-031/liquid-glass/shots/after/` and quit the Debug app
- [x] T015 Check the glass parts live with `screencapture` of the real window (needs an unlocked screen)
  - GUI check 2026-12-03, gui-checks/shots/032/01-images-top.png to 04-terminal-ended.png: scroll edge effects and the terminal glass panel (drop hint overlay not captured).
- [x] T016 Check Reduce Transparency and Increase Contrast live (needs System Settings on an unlocked screen)
  - GUI check 2026-12-03, gui-checks/shots/032/05-rt-terminal.png to 07-ic-stats.png: Reduce Transparency and Increase Contrast, both set back to off.
- [x] T017 Check the toolbar overflow order at the minimum window width on macOS 26.1 or later (needs window resize on an unlocked screen)
  - GUI check 2026-12-03, gui-checks/shots/032/08-min-containers.png to 08-min-builds.png: at the minimum width (1160 pt) no toolbar item overflows, so the order is not visible.
- [ ] T018 Check the app on macOS 26.0 (needs a macOS 26 Mac or VM)
  - Still open after the GUI check 2026-12-03: needs a Mac or VM with macOS 26.0.
- [x] T019 Write the PR with the summary table and `/Volumes/SanDisk2Tb/builds/gantry-031/liquid-glass/REPORT.md`

## Dependencies

- T001 before any code change. T003 blocks T004 to T009.
- T015 to T018 need an unlocked screen or other hardware. If they cannot run, they stay open and the PR says so.
