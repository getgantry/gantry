<!-- STE deviation: spec-kit template headings, task format, product names, API paths and CLI flags stay verbatim. -->
# Tasks: Models Section for Docker Model Runner

**Input**: `/specs/030-model-runner/`

## Phase 1: Foundational (DockerKit)

- [x] T001 `ModelRunnerModel`, `ModelPullMessage` (also HTML-escaped lines), `ModelDeleteEntry` and chat types in `Packages/DockerKit/Sources/DockerKit/ModelRunner/ModelRunnerModels.swift`
- [x] T002 `ModelRunnerTransport`, `PrefixedModelRunnerTransport` (`/exp/vDD4.40`) and `HTTPModelRunnerTransport` (ephemeral `URLSession`) in `Packages/DockerKit/Sources/DockerKit/ModelRunner/ModelRunnerTransport.swift`
- [x] T003 `ModelRunnerClient` (list, pull stream, remove, chat with `max_tokens` 256) and `ModelRunnerError` in `Packages/DockerKit/Sources/DockerKit/ModelRunner/ModelRunnerClient.swift`
- [x] T004 `DockerClient.listContainers(labels:)` and `DockerClient.engineTransport`
- [x] T005 Tests with live fixtures (DMR v1.2.11, 2026-12-02) in `Packages/DockerKit/Tests/DockerKitTests/ModelRunnerTests.swift`

## Phase 2: User Story 1 - See the local models (P1)

- [x] T006 [US1] `ModelRunnerRoute`, `ModelRunnerLocator` and `ModelRunnerEndpoints` in `Packages/AppCore/Sources/AppCore/ModelRunner/ModelRunnerRoute.swift`
- [x] T007 [US1] `HostSession+ModelRunner.swift`: detection after connect (Docker hosts only), `refreshModels`, SSH tunnel to the controller port, stop on disconnect, test seam, Debug override `GANTRY_DEBUG_MODEL_RUNNER_URL`
- [x] T008 [US1] `HostSection.models` (hidden on Apple hosts and without DMR), `DetailSelection.model`, and the `ModelsView` list in `App/Views/Models/`

## Phase 3: User Story 2 - Pull a model (P1)

- [x] T009 [US2] `ModelPullTracker` (bytes of each layer and the total) in `Packages/AppCore/Sources/AppCore/ModelRunner/ModelRunnerRoute.swift`
- [x] T010 [US2] `HostSession.pullModel`, `ModelPullOperation` (Activity) and `PullModelSheet` in `App/Views/Models/`

## Phase 4: User Story 3 - Remove a model (P1)

- [x] T011 [US3] `DestructiveAction.Kind.removeModel` with Force Remove, the texts in `App/Views/Shared/DestructiveActionText.swift`, and `HostSession.removeModel`

## Phase 5: User Story 4 - Test a model and copy the endpoint (P2)

- [x] T012 [US4] `HostSession.runModelPrompt` and the prompt test panel and endpoint box in `App/Views/Models/ModelDetailView.swift`

## Phase 6: Polish and checks

- [x] T013 AppCore tests for T006, T007, T009, T011, T012 in `Packages/AppCore/Tests/AppCoreTests/ModelRunnerTests.swift`
- [x] T014 Strings in the catalogs in 28 languages; `scripts/check-localization.py` shows 0 problems
- [x] T015 `open/models?host=&item=` link (`AppLink.sectionTargets`, `AppLinkItem.detail`) and `docs/automation.md`
- [x] T016 `swift test` for DockerKit (398 tests) and AppCore (1012 tests)
- [x] T017 Debug build of the app with `xcodebuild`
- [x] T018 Live: `ModelRunnerClient` against the real `docker/model-runner:latest` server under Apple `container` (`liveModelRunnerPullListChatRemove`, `GANTRY_DMR_LIVE_URL`): pull with progress, list, prompt, remove. Passed on 2026-12-02 against server v1.2.11 (12 s)
- [x] T019 Live UI check through `scripts/gantry-ctl` with the Debug override on the nettop host: the list, the detail, the endpoint box and the test panel render with data from the real DMR server (shots in `/Volumes/SanDisk2Tb/builds/gantry-031/model-runner/shots/`). The hidden section on Apple and nettop hosts is covered by the session tests (`supportsModels`): the in-app snapshot renders the sidebar white.
- [x] T021 Live UI clicks: Pull Model sheet with progress in Activity, Run of a test prompt, Remove with the confirmation dialog. Open: the screen was locked on 2026-12-02, so no clicks were possible. The same client calls passed in T018.
  - GUI check 2026-12-03, gui-checks/shots/030/01-models-empty.png to 07-after-remove.png: Pull Model with progress in Activity, prompt Run, Remove with confirmation.
- [ ] T020 Live: detection and the SSH tunnel on a Docker Engine host with `docker-model-plugin`. Open: nettop (Docker 29.6.2) has no DMR (`docker model` is unknown, `GET /models` on the Engine gives 404), and the task does not allow installs there. The Docker Desktop route (`/exp/vDD4.40`) is also not checked live: no Docker Desktop is available.

## Dependencies

Phase 1 blocks all stories. US2, US3 and US4 need US1 (the section and the session state).
