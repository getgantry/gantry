<!-- STE deviation: spec-kit template headings, task format, product names, API paths and CLI flags stay verbatim. -->
# Feature Specification: Models Section for Docker Model Runner

**Feature Branch**: `feat/model-runner`
**Created**: 2026-12-02
**Status**: Implemented. The UI clicks passed on 2026-12-03 (T021). Open: the live check on a Docker Engine host with DMR (tasks.md T020).
**Input**: User description: "A Models section for Docker hosts with Docker Model Runner (DMR):
detect it, show local models, pull with progress in Activity, remove, run a short prompt
in a test panel through the OpenAI-compatible endpoint, show the endpoint URL to copy.
Hidden on Apple hosts and on Docker hosts without DMR."

## User Scenarios and Testing

### User Story 1 - See the local models (Priority: P1)

A user connects to a Docker host that has Docker Model Runner. The sidebar of the host shows
a "Models" section. The section lists the models on the host. Each row shows the name, the
size, the quantization, the format and the parameter count.

**Why this priority**: Users must see which models use the disk of the host before they can
manage them. Today they run `docker model ls` in a terminal.

**Independent Test**: Connect to a host with DMR and one model. The Models section shows the
model with its size and quantization.

**Acceptance Scenarios**:

1. **Given** a Docker host with DMR, **When** the session connects, **Then** Gantry finds DMR
   and shows the Models section.
2. **Given** an Apple `container` host, **Then** the Models section does not show.
3. **Given** a Docker host without DMR, **Then** the Models section does not show, and the
   host is not shown as broken.
4. **Given** the Models section, **When** the user chooses Refresh, **Then** Gantry reads the
   list again.

### User Story 2 - Pull a model (Priority: P1)

The user chooses "Pull Model…", types a reference such as `ai/smollm2` and chooses Pull. The
pull shows in Activity and in the menu bar with the bytes done of the total. When it ends,
the model is in the list.

**Acceptance Scenarios**:

1. **Given** a reference, **When** the user pulls it, **Then** the operation shows the bytes
   that DMR reports, and a fraction when DMR gives the total.
2. **Given** a model that is already on the host, **Then** the operation ends with the DMR
   message ("Using cached model").
3. **Given** a reference that does not exist, **Then** the operation fails with the DMR error.
4. **Given** a pull in progress, **When** the user cancels it in Activity, **Then** the pull stops.

### User Story 3 - Remove a model (Priority: P1)

The user selects a model and chooses Remove. Gantry asks for confirmation with the shared
destructive dialog (and Touch ID when it is on). After the remove the model is not in the list.

**Acceptance Scenarios**:

1. **Given** a model, **When** the user confirms Remove, **Then** Gantry deletes the model
   with the tag that the list shows.
2. **Given** DMR refuses the remove (conflict, for example a model with more tags),
   **Then** Gantry shows the error and the dialog offers Force Remove.

### User Story 4 - Test a model and copy the endpoint (Priority: P2)

The detail of a model shows the OpenAI-compatible endpoint URL with a Copy button, and a
test panel. The user types a short prompt and chooses Run. Gantry shows the answer of the
model and the time it took.

**Acceptance Scenarios**:

1. **Given** a selected model, **When** the user runs a prompt, **Then** Gantry sends one chat
   completion with at most 256 tokens and shows the text of the first choice.
2. **Given** DMR returns an error (model not found, engine error), **Then** the panel shows it.
3. **Given** the endpoint box, **Then** it shows the URL for programs on the host and the URL
   for containers, and each has a Copy button.

### Edge Cases

- DMR stops after Gantry found it: the list shows the error, and Refresh checks again.
- An SSH host: DMR listens on the loopback of the remote host. Gantry reaches it through an
  SSH tunnel. The endpoint URL that Gantry shows is the URL on the remote host.
- A model with no tag (only an id) shows its short id.
- An empty list shows "No Models" with a Pull button.
- DMR escapes the progress lines as HTML when the request does not ask for JSON; Gantry asks
  for JSON and also reads escaped lines.

## Requirements

- **FR-001**: Gantry MUST detect DMR only on Docker hosts. On Docker Desktop it MUST use the
  Engine socket with the `/exp/vDD4.40` prefix. On Docker Engine it MUST find the controller
  container (labels `com.docker.desktop.service` and
  `com.docker.model-runner.role=controller`) and use its published port on the loopback of
  the host (12434 by default).
- **FR-002**: Gantry MUST confirm DMR with `GET /models` before it shows the section.
- **FR-003**: Gantry MUST show name, size, quantization, format and parameters for each model.
- **FR-004**: The pull MUST use `POST /models/create` and an operation in the `OperationCenter`
  with byte progress.
- **FR-005**: The remove MUST use `DELETE /models/{name}` through `DestructiveAction`.
- **FR-006**: The test panel MUST use `POST /engines/v1/chat/completions` with `max_tokens` 256.
- **FR-007**: The endpoint URLs MUST follow the DMR docs: `http://localhost:<port>/engines/v1`
  on the host; `http://model-runner.docker.internal/engines/v1` (Docker Desktop) or
  `http://172.17.0.1:<port>/engines/v1` (Docker Engine) from containers.
- **FR-008**: The section MUST NOT show on Apple hosts or on Docker hosts without DMR.
- **FR-009**: Prompts and answers stay in memory. Gantry sends them only to the DMR of the
  selected host.

## Key Entities

- **Model**: id (digest), tags, created, format, quantization, parameters, architecture, size.
- **Model runner route**: Docker Desktop through the Engine socket, or a TCP port on the host.
- **Pull message**: type (progress, success, warning, error), message, total, layer bytes.

## Success Criteria

- **SC-001**: On a host with DMR, the Models section shows within 5 seconds of the connection.
- **SC-002**: A pull of `ai/smollm2:135M-Q4_0` shows byte progress and the model in the list.
- **SC-003**: A prompt to that model shows an answer in the test panel.
- **SC-004**: On this Mac (Apple `container` only) and on nettop (Docker 29.6.2 without DMR),
  no Models section shows.

## Assumptions

- Docker Desktop users enabled DMR in Docker Desktop. Docker Engine users installed
  `docker-model-plugin`, which starts the controller container. Gantry installs nothing.
- The host-side TCP port of Docker Desktop is off by default. The endpoint box says that it
  must be on in Docker Desktop settings.
- A short prompt test needs no streaming.

## Research

Sources, read on 2026-12-02:

- DMR API reference, https://docs.docker.com/ai/model-runner/api-reference/: sections
  "Determine the base URL" (Docker Engine `http://localhost:12434`, containers
  `http://172.17.0.1:12434`; Docker Desktop containers `http://model-runner.docker.internal`,
  Unix socket example with `/exp/vDD4.40`), "DMR native endpoints" (`POST /models/create`,
  `GET /models`, `GET /models/{namespace}/{name}`, `DELETE /models/{namespace}/{name}`) and
  "OpenAI-compatible API" (`/engines/v1/chat/completions`, `/engines/v1/models`).
- Get started, https://docs.docker.com/ai/model-runner/get-started/: "TCP support is enabled by
  default for Docker Engine on port 12434"; Docker Engine installs `docker-model-plugin`.
- The docs do not give the JSON bodies. They come from the source `github.com/docker/model-runner`
  at commit `c3668de` (`pkg/inference/models/api.go`, `http_handler.go`,
  `pkg/distribution/oci/progress.go`, `cmd/cli/desktop/context.go`,
  `cmd/cli/pkg/standalone/labels.go`) and from a live run of the image
  `docker/model-runner:latest` (server v1.2.11) under Apple `container` 1.7.1 on 2026-12-02.
- nettop (Docker 29.6.2) has no DMR on 2026-12-02: `docker model` is an unknown command,
  `GET /models` on the Engine socket returns 404. Nothing was installed there.
