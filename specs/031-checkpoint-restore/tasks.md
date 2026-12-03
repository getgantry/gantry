<!-- STE deviation: spec-kit template headings, task format, product names, Swift names, CLI flags and paths stay verbatim. -->
# Tasks: Container Checkpoints (Experimental)

**Input**: `/specs/031-checkpoint-restore/`

## Phase 1: Setup

- [x] T001 Set `.specify/feature.json` to `specs/031-checkpoint-restore`; build output in `/Volumes/SanDisk2Tb/builds/gantry-031/checkpoint/`
- [x] T002 Read nettop over SSH: Docker 29.6.2, `ExperimentalBuild` false, no `criu`; capture the 501 and 400 replies. The daemon config is not changed

## Phase 2: DockerKit

- [x] T003 [US2] Add `ContainerCheckpoint` and `CheckpointCreateRequest` in `Packages/DockerKit/Sources/DockerKit/Models/ContainerCheckpoint.swift`
- [x] T004 [US2] [US4] Add `listCheckpoints`, `createCheckpoint(leaveRunning:)`, `deleteCheckpoint`, `startContainer(id:fromCheckpoint:)` in `Endpoints/Checkpoints.swift`
- [x] T005 [US1] Add `probeCheckpointEndpoint()` and `SystemInfo.experimentalBuild`
- [x] T006 [US1] Apple transport: the checkpoint endpoints and `start?checkpoint=` throw a 501 "Checkpoints" error
- [x] T007 Tests in `EndpointCoverageTests.swift` (request shapes, real replies of Docker 28.5.2 `--experimental`) and `AppleContainerTransportTests.swift`

## Phase 3: AppCore

- [x] T008 [US1] `CheckpointSupport.needsProbe` and `decide` in `Packages/AppCore/Sources/AppCore/ContainerCheckpoints.swift`
- [x] T009 [US2] [US3] `ContainerCheckpoints`: name rule, `nameProblem`, `defaultName`, `failure(for:)` with texts
- [x] T010 [US1] `HostCapabilities.checkpoints` (Docker on, Apple off) and `HostSession.checkpointSupport`, refreshed after `/info` in `refreshAll`
- [x] T011 [US2] [US4] `HostSession` list, create, restore and delete in `HostSession+Checkpoints.swift`; a "not experimental" error hides the tab
- [x] T012 [US4] `DestructiveAction.deleteCheckpoint` and its texts
- [x] T013 Tests in `Packages/AppCore/Tests/AppCoreTests/ContainerCheckpointsTests.swift`

## Phase 4: App

- [x] T014 [US1] [US4] `ContainerCheckpointsView`: header with the "Experimental" badge, list, Restore (off while running), Delete with confirmation, errors with explanation and daemon message
- [x] T015 [US2] `CreateCheckpointSheet`: name with default and checks, "Leave running", errors
- [x] T016 [US1] Checkpoints tab in `ContainerDetailView`, only when `checkpointSupport.isSupported`
- [x] T017 Strings in both catalogs with 28 languages; `python3 scripts/check-localization.py` shows 0 problems

## Phase 5: Checks

- [x] T018 `swift test` of DockerKit (390 tests) and AppCore (1010 tests)
- [x] T019 `xcodebuild` Debug build of the app
- [x] T020 Running Debug app through `gantry-ctl` links, with `docker:28-dind --experimental` on this Mac (socket published with `--publish-socket`): the tab and the badge show, the empty state shows, a checkpoint row shows and Restore is off for a running container. On nettop and on the Apple host the tab is not there (SC-001). Screenshots in `/Volumes/SanDisk2Tb/builds/gantry-031/checkpoint/shots/`. Test container and image removed
- [ ] T021 SC-002: create and restore a real checkpoint. Needs a Docker host with `--experimental` and CRIU. nettop has neither, the task does not allow a change of its daemon config, and Alpine dind has no `criu` package
  - Still open after the GUI check 2026-12-03: Restore needs CRIU on the host, and the dind host has no CRIU.
- [x] T022 SC-003 and the sheet in the running app (type a name, Create, see the "CRIU is not installed" text; Delete confirmation). The screen was locked, so no clicks were possible. The text comes from the real daemon reply in the unit tests
  - GUI check 2026-12-03, gui-checks/shots/031/01-checkpoints-tab.png to 06-after-delete.png: Checkpoints tab, Create sheet with the CRIU error, Delete confirmation. The layout FAIL at 1160 pt is fixed in spec 033 (polish/shots/01-min-light-checkpoints.png, 01-min-dark-checkpoints.png).
