<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, Docker API keys and paths, daemon messages and CLI names stay verbatim. -->
# Feature Specification: Container Checkpoints (Experimental)

**Feature Branch**: `feat/checkpoint-restore`

**Created**: 2026-12-03

**Status**: Implemented. The sheet checks passed on 2026-12-03 (T022, layout fixed in spec 033). Open: the live check with CRIU (T021).

**Input**: User description: "Container checkpoints, experimental, Docker only. Use the Engine API `POST /containers/{id}/checkpoints`, `GET .../checkpoints`, `DELETE .../checkpoints/{name}`, and start with `checkpoint=` (needs the daemon in experimental mode and CRIU on the host). Detect support from `/info` (`ExperimentalBuild`) and a probe. Show the feature only when it is supported, with an "Experimental" badge. Create (with a "leave running" option), list, restore (start from a checkpoint), delete. Clear error texts for a missing CRIU. Hidden on Apple hosts."

## Context

Docker can save the memory and process state of a running container to a checkpoint with CRIU, and start the container again from that state. The feature is experimental in the Docker Engine. The daemon must run with `"experimental": true` (or `dockerd --experimental`), and the host must have the `criu` binary.

The Engine API (v1.47 and later, same shape since v1.25):

- `GET /containers/{id}/checkpoints` returns `[{"Name": "c1"}]`.
- `POST /containers/{id}/checkpoints` with the body `{"CheckpointID": "c1", "Exit": true}` returns `201`. `Exit: true` stops the container after the checkpoint (the Docker CLI default). `Exit: false` is `docker checkpoint create --leave-running`.
- `DELETE /containers/{id}/checkpoints/{name}` returns `204`.
- `POST /containers/{id}/start?checkpoint=c1` starts a stopped container from the checkpoint.

A Docker daemon that is not in experimental mode answers the three checkpoint endpoints with `501` and `{"message": "This experimental feature is disabled by default. Start the Docker daemon in experimental mode in order to enable it."}`. It answers `start?checkpoint=` with `400` and `{"message": "checkpoint is only supported in experimental mode"}`. These replies come from Docker 29.6.2 on nettop. Docker 28.5.2 with `--experimental` and no CRIU answers a create with `500` and `Cannot checkpoint container …: … CRIU version check failed: exec: "criu": executable file not found in $PATH …`, a bad name with `500` and `Invalid checkpoint ID (.bad name), only [a-zA-Z0-9][a-zA-Z0-9_.-] are allowed`, and the probe with `404` `No such container`.

Apple `container` 1.7.1 has no checkpoint or restore command (`container --help` lists none). Each container is a lightweight VM, and the CLI has no way to save or load its memory state. Thus Gantry hides the feature on Apple hosts, and the Apple transport answers the checkpoint endpoints with a clear 501.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Know when checkpoints are available (Priority: P1)

Gantry shows the Checkpoints tab of a container only when the host can make checkpoints. The tab has an "Experimental" badge.

**Independent Test**: Connect to a daemon with `--experimental`. The container detail has a Checkpoints tab with the badge. Connect to nettop (not experimental). The tab is not there.

**Acceptance Scenarios**:

1. **Given** a Docker host whose `/info` has `"ExperimentalBuild": false`, **When** the user opens a container, **Then** the Checkpoints tab is not there, and Gantry sends no probe.
2. **Given** `"ExperimentalBuild": true`, **When** Gantry connects, **Then** Gantry probes `GET /containers/{probe}/checkpoints` once. A `200` or a `404` ("No such container") means that the endpoint is live, and the tab shows. A `501` hides the tab.
3. **Given** an Apple host, **When** the user opens a container, **Then** the tab is not there, and Gantry sends no probe.
4. **Given** the tab, **When** it shows, **Then** it has the text "Experimental" next to the title, not a color only.

### User Story 2 - Make and list checkpoints (Priority: P1)

The user opens the Checkpoints tab of a running container and clicks "Create Checkpoint…". A sheet asks for a name (a default name is filled in) and has the option "Leave running" (off by default, as in the Docker CLI). The list shows the checkpoints of the container.

**Acceptance Scenarios**:

1. **Given** the name "before-upgrade" and "Leave running" off, **When** the user clicks Create, **Then** Gantry sends `{"CheckpointID": "before-upgrade", "Exit": true}`, the container stops, and the list shows the checkpoint.
2. **Given** "Leave running" on, **When** the user clicks Create, **Then** Gantry sends `"Exit": false`, and the container keeps running.
3. **Given** a name that is empty, has a space or starts with a dot, **When** the user types it, **Then** Create is off and a line tells the rule (letters, digits, `_`, `.`, `-`; the first character is a letter or a digit). This is the rule of the Docker daemon.
4. **Given** a name that is in the list, **When** the user types it, **Then** Create is off and a line says that the name is in use.
5. **Given** a stopped container, **When** the tab shows, **Then** "Create Checkpoint…" is off and a line says that only a running container can be saved.

### User Story 3 - Clear errors when CRIU is missing (Priority: P1)

**Acceptance Scenarios**:

1. **Given** a host without `criu`, **When** the create fails with a message that has `criu` and "executable file not found" (or "not found", "no such file"), **Then** the sheet shows "CRIU is not installed on the Docker host. Install the criu package on the host, then try again." and the daemon message under it.
2. **Given** another CRIU failure (the message has `criu`), **When** the create or the restore fails, **Then** Gantry shows "CRIU could not save or restore the container." and the daemon message.
3. **Given** a `501` "experimental feature is disabled", **When** any checkpoint call fails, **Then** Gantry tells that the daemon is not in experimental mode and hides the tab.

### User Story 4 - Restore and delete (Priority: P2)

**Acceptance Scenarios**:

1. **Given** a stopped container and a checkpoint, **When** the user clicks Restore, **Then** Gantry sends `POST /containers/{id}/start?checkpoint=<name>` and refreshes the container list.
2. **Given** a running container, **When** the tab shows, **Then** Restore is off, with the help text "Stop the container to restore a checkpoint."
3. **Given** a checkpoint, **When** the user clicks Delete, **Then** the shared destructive-action confirmation asks first, then Gantry sends `DELETE /containers/{id}/checkpoints/<name>` and the row goes away.

## Requirements

- **FR-001**: DockerKit MUST decode `GET /containers/{id}/checkpoints` (`Name`; a `null` body is an empty list), encode the create body (`CheckpointID`, `Exit`), and send delete and `start?checkpoint=`. The name rule (FR-004) keeps names safe in the path.
- **FR-002**: `SystemInfo` MUST decode `ExperimentalBuild` (missing is `false`).
- **FR-003**: AppCore MUST decide the support from the host capability, `ExperimentalBuild` and the probe status in a pure function with tests: `unknown`, `notExperimental`, `unsupportedHost`, `supported`.
- **FR-004**: AppCore MUST validate names with the daemon rule `^[a-zA-Z0-9][a-zA-Z0-9_.-]*$` and reject a name that is in use.
- **FR-005**: AppCore MUST sort a daemon error into `notExperimental`, `criuMissing`, `criuFailed`, `containerNotRunning`, `other`, with a localized text for each, in a pure function with tests on the real daemon messages.
- **FR-006**: `HostCapabilities.checkpoints` MUST be on for Docker and off for Apple. The Apple transport MUST answer the checkpoint endpoints and `start?checkpoint=` with a 501 that names the feature.
- **FR-007**: Delete MUST use the shared `DestructiveAction` confirmation.
- **FR-008**: Every new string MUST be in the catalogs with all 28 languages.

## Success Criteria

- **SC-001**: On nettop (Docker 29.6.2, not experimental), the tab is not there. `ExperimentalBuild` is false, so Gantry sends no probe and no checkpoint request.
- **SC-002**: On a daemon with `--experimental` and CRIU, a checkpoint of a counter container, then a restore, continues the counter from the saved value.
- **SC-003**: On a daemon with `--experimental` and no CRIU, the create sheet shows the "CRIU is not installed" text.
