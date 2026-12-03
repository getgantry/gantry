<!-- STE deviation: spec-kit template headings, product names, Swift names, API paths and file paths stay verbatim. -->
# Implementation Plan: Container Checkpoints (Experimental)

**Branch**: `feat/checkpoint-restore` | **Date**: 2026-12-03 | **Spec**: [spec.md](spec.md)

## Summary

DockerKit gets `ContainerCheckpoint`, `CheckpointCreateRequest`, `listCheckpoints`, `createCheckpoint`, `deleteCheckpoint`, `startContainer(id:fromCheckpoint:)` and `probeCheckpointEndpoint()`. `SystemInfo` gets `experimentalBuild`. The Apple transport answers the checkpoint endpoints and `start?checkpoint=` with a 501. AppCore gets `CheckpointSupport` (pure decision), `ContainerCheckpoints` (name rule, default name, error kinds and texts), `HostCapabilities.checkpoints`, `HostSession.checkpointSupport` and the session calls in `HostSession+Checkpoints.swift`. The app gets a Checkpoints tab with an "Experimental" badge, a Create Checkpoint sheet and a `deleteCheckpoint` destructive action.

## Research

- Engine API v1.47: `GET/POST /containers/{id}/checkpoints`, `DELETE /containers/{id}/checkpoints/{name}`, `POST /containers/{id}/start?checkpoint=`. Create body `{"CheckpointID", "Exit"}`; the CLI default is `Exit: true`, and `--leave-running` sends `false`.
- nettop (Docker 29.6.2): `/info` has `"ExperimentalBuild": false`; the endpoints answer 501, and start with `checkpoint=` answers 400. `criu` is not installed. The daemon config is not changed (task rule), so the live check with CRIU stays open.
- `docker:28-dind` with `dockerd --experimental` under Apple `container` gives an experimental daemon on this Mac. Its socket goes to the Mac with `container run --publish-socket`, so a Debug build connects to it as a Local host with a socket override. Alpine has no `criu` package (also not in edge), so a real checkpoint was not possible there.
- Apple `container` 1.7.1: `container --help` lists no checkpoint or restore command.

## Detection

1. `HostCapabilities.checkpoints` is false on Apple hosts: no probe, the tab is hidden.
2. After each `refreshAll`, `refreshCheckpointSupport()` reads `info.experimentalBuild`. False: `.notExperimental`, no probe.
3. True: one `GET /containers/gantry-checkpoint-probe/checkpoints`. 200 or 404 is `.supported`; 501 is `.notExperimental`; other statuses stay `.unknown`. After `.supported` the probe does not run again.
4. A 501 or an "experimental mode" error from any checkpoint call sets `.notExperimental`, which hides the tab.

CRIU cannot be found through the API. Gantry explains a missing CRIU from the create error.

## Constitution Check

- I (HIG): a tab in the segmented control, a text badge, `ContentUnavailableView` for the empty state, a standard sheet.
- II (logic in packages): the decision, the name rule, the default name and the error kinds are pure functions in AppCore with Swift Testing tests on real daemon replies. DockerKit tests check the request shapes. The views only show state.
- III (no required tools): hidden on Apple hosts and on Docker hosts without experimental mode. A missing CRIU is explained, not shown as a broken host.
- IV (data safety): delete uses `DestructiveAction` (Touch ID when it is on). Create without "Leave running" stops the container; the sheet says so.
- V (strings): 24 new keys (17 in `App/Localizable.xcstrings`, 7 in the AppCore catalog) with 28 languages.

## Files

- `Packages/DockerKit/Sources/DockerKit/Models/ContainerCheckpoint.swift`, `Endpoints/Checkpoints.swift`, `Models/SystemInfo.swift`, `AppleContainer/AppleContainerTransport.swift`
- `Packages/DockerKit/Tests/DockerKitTests/EndpointCoverageTests.swift`, `AppleContainerTransportTests.swift`
- `Packages/AppCore/Sources/AppCore/ContainerCheckpoints.swift`, `HostSession+Checkpoints.swift`, `HostSession.swift`, `DockerHost.swift`, `DestructiveAction.swift`
- `Packages/AppCore/Tests/AppCoreTests/ContainerCheckpointsTests.swift`
- `App/Views/Containers/ContainerCheckpointsView.swift`, `CreateCheckpointSheet.swift`, `ContainerDetailView.swift`, `App/Views/Shared/DestructiveActionText.swift`
- `App/Localizable.xcstrings`, `Packages/AppCore/Sources/AppCore/Resources/Localizable.xcstrings`
