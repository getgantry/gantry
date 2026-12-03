<!-- STE deviation: spec-kit template headings, task format, product names, Swift names, CLI flags and paths stay verbatim. -->
# Tasks: Move from Docker Desktop or OrbStack

**Input**: `/specs/026-migrate-from-docker-desktop/`

**Tests**: Swift Testing in AppCore (constitution principle II). Detection uses fixture folders. Live copy check from `nettop.local` (Docker over SSH) into this Mac (Apple `container`) with the prefix `gantry-migtest`.

## Phase 1: Feature folder and build output

- [x] T001 Set `.specify/feature.json` to `specs/026-migrate-from-docker-desktop`. Build output in `/Volumes/SanDisk2Tb/builds/gantry-031/migrate/`

## Phase 2: Detection and host plan (US1)

- [x] T002 Add `MigrationEnvironment` (with the seam `GANTRY_MIGRATION_HOME`), `DockerTool`, `DetectedTool`, `MigrationDetector.detect(in:)` in Packages/AppCore/Sources/AppCore/Migration/MigrationDetector.swift
- [x] T003 Add `HostCandidate`, `MigrationHostPlan.state(of:existing:defaultLocalSocket:)` and `host(for:)` in Packages/AppCore/Sources/AppCore/Migration/MigrationHostPlan.swift
- [x] T004 Tests: each tool found from its app, socket or context in a fixture folder. Colima profiles, the `/var/run/docker.sock` link, duplicates by socket link and by SSH endpoint, unsupported endpoints. File: Packages/AppCore/Tests/AppCoreTests/MigrationTests.swift

## Phase 3: Copy (US2)

- [x] T005 Add `ByteStreamArchiveReader` and `AppleImageLoadWriter` in Packages/AppCore/Sources/AppCore/Migration/HostSession+Migration.swift (a new file, so that the base PR #91 keeps its own file)
- [x] T006 Add `MigrationCopyPlan.images(source:target:)` and `volumes(source:target:)` in Packages/AppCore/Sources/AppCore/Migration/MigrationCopyPlan.swift
- [x] T007 Add `HostSession.copyImage(_:to:progress:)` (Docker source, Apple target, no file on the Mac) in Packages/AppCore/Sources/AppCore/Migration/HostSession+Migration.swift
- [x] T008 Tests: copy plan (tags, `<none>`, canonical match on the target), image load arguments, the writer with a fake CLI in Packages/AppCore/Tests/AppCoreTests/MigrationTests.swift

## Phase 4: Compose summary (US3)

- [x] T009 Add `MigrationComposeSummary.projects(in:localFiles:)` in Packages/AppCore/Sources/AppCore/Migration/MigrationComposeSummary.swift
- [x] T010 Tests: grouping, sorted services, config files split at commas, local file flag in Packages/AppCore/Tests/AppCoreTests/MigrationTests.swift

## Phase 5: App

- [x] T011 Add the assistant sheet and its three steps in App/Views/Migration/
- [x] T012 Add the welcome card to App/Views/Dashboard/FleetDashboardView.swift (only when Gantry finds a tool, and the user can close it)
- [x] T013 Add the File menu item "Move from Docker Desktop or OrbStack…" in App/GantryApp.swift and present the sheet from App/Views/ContentView.swift
- [x] T014 Add `MigrationActions` (one Activity operation for each image and volume) in App/Views/Migration/MigrationActions.swift
- [x] T015 Add the links `gantry://migrate?step=` and Debug `gantry://debug/migrate` in Packages/AppCore/Sources/AppCore/AppLink.swift and App/AppLinks/AppLinkHandler.swift, with tests in AppLinkTests, and document them in docs/automation.md
- [x] T016 Add all new strings to App/Localizable.xcstrings and Packages/AppCore/Sources/AppCore/Resources/Localizable.xcstrings with 28 languages. `scripts/check-localization.py` reports 0 problems

## Phase 6: Checks

- [x] T017 `swift test` of AppCore and DockerKit pass. The app builds with `xcodebuild`. CI (ci.yml) does not run on this stacked PR, so these checks ran on this Mac
- [x] T018 Live: the assistant with a fixture home shows the found tools (screenshot in `/Volumes/SanDisk2Tb/builds/gantry-031/migrate/shots/`)
- [x] T019 Live: copy `gantry-migtest/alpine:1` and the volume `gantry-migtest-vol` from `nettop.local` into this Mac. The image runs, the volume checksum matches and the source does not change. Then remove the test data on both sides
- [x] T020 Live: Add Hosts in step 1 adds a host from a fixture context, and a second run shows "Already added". Open: the screen was locked during the work, so no click was possible. Unit tests cover the duplicate check (`MigrationHostPlanTests`)
  - GUI check 2026-12-03, gui-checks/shots/026/02-step-hosts.png to 05-second-run.png: Add Hosts adds OrbStack, a second run shows "Already added as OrbStack". Spec 033 adds Cancel.

## Phase 7: Fixes from the live checks

- [x] T021 The welcome card did not show: a `.task` on an empty view does not run. The dashboard now finds the tools and gives them to the card
- [x] T022 `.sheet(isPresented:)` showed the old step of a link. The sheet now uses `.sheet(item:)` with the step
- [x] T023 `debug/snapshot` also writes an open sheet to `<name>-sheet.png` (App/AppLinks/AppLinkHandler.swift, docs/automation.md)
