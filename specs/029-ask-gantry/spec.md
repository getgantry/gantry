<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, API names and paths stay verbatim. -->
# Feature Specification: Ask Gantry

**Feature Branch**: `feat/ask-gantry`

**Created**: 2026-12-02

**Status**: Implemented. The click checks of the palette row and of Run passed on 2026-12-03 (tasks.md T018).

**Input**: User description: "Ask Gantry: a text field in the ⌘K palette (and a window) where the user writes a request in natural language ('stop all containers of project shop', 'why does web restart', 'free some disk space'). It uses Apple Foundation Models (on-device) with tool calling over the AppCore actions. Read-only tools run directly; every state-changing action is shown as a plan and runs only after the user clicks Run; destructive ones use the destructive-action component. Answers cite the data they used. No network calls to other providers. Handle the context window limit. When Apple Intelligence is off or unavailable, show a clear state and do nothing."

## Context

Gantry already uses Apple Foundation Models for "Explain this failure" (spec 009). That feature
looks at one failure. Users also ask general questions about a host, and they want to do
small jobs on many items with one sentence.

The on-device model has a context window of 8192 tokens (measured on this Mac, macOS 27.2).
A host can have hundreds of containers and long logs. Thus Gantry gives the model a short
summary first, and the model reads more with tools.

## User Scenarios and Testing

### User Story 1 - Ask a question about a host (Priority: P1)

The user types "why does web restart" in the ⌘K palette and selects "Ask Gantry". The Ask
Gantry window opens and shows the answer. Below the answer, the window lists the data that
the answer used, for example "Logs of web (200 lines)" and "Settings of web".

**Why this priority**: Questions are the most frequent use, and they change nothing.

**Independent Test**: With a container `web` that restarts, ask "why does web restart". The
answer names the cause from the logs, and the sources list "Logs of web".

**Acceptance Scenarios**:

1. **Given** Apple Intelligence is on, **When** the user asks a question, **Then** Gantry
   sends the question and a summary of the host to the on-device model.
2. **Given** the model calls a read-only tool, **When** the tool runs, **Then** it reads the
   data at once and adds a source to the answer.
3. **Given** an answer, **When** it shows, **Then** the sources show below it.

### User Story 2 - Make a plan and run it (Priority: P1)

The user asks "stop all containers of project shop". Gantry shows a plan: "Stop: shop-web-1,
shop-db-1". Nothing changes yet. The user clicks Run. The containers stop, and the progress
shows in Activity.

**Acceptance Scenarios**:

1. **Given** the model proposes an action, **When** the answer shows, **Then** Gantry shows
   each step with its exact targets, and nothing has run.
2. **Given** a plan, **When** the user clicks Run, **Then** Gantry runs the steps in order with
   the existing bulk actions.
3. **Given** a plan with a remove step, **When** the user clicks Run, **Then** the shared
   destructive confirmation shows (with Touch ID when it is on). If the user cancels it,
   no step runs.
4. **Given** the model names a container that does not exist, or a stop of a stopped
   container, **When** Gantry builds the plan, **Then** Gantry leaves that target out and
   tells the user why.

### User Story 3 - Free disk space (Priority: P2)

The user asks "free some disk space". The model reads the disk use and proposes to remove
the stopped containers and the dangling images. The plan lists each container and image by
name.

**Acceptance Scenarios**:

1. **Given** a proposal "remove stopped containers", **When** Gantry builds the plan,
   **Then** the step lists the stopped containers of the host by name.
2. **Given** a proposal "remove unused images", **When** Gantry builds the plan, **Then** the
   step lists only images that no container uses.

### User Story 4 - Apple Intelligence is not available (Priority: P1)

**Acceptance Scenarios**:

1. **Given** Apple Intelligence is off, the Mac is not eligible, or the model is not ready,
   **When** the user opens Ask Gantry, **Then** the window says why and the Ask button is
   not available. Gantry sends nothing.
2. **Given** the setting "Ask Gantry" is off, **When** the user types in the palette,
   **Then** the palette shows no "Ask Gantry" row.

### Edge Cases

- A question that fills the context window: Gantry asks again once, with a smaller summary,
  smaller tool results and fewer tool calls, and says that the answer used less data.
- A host that is not connected: the window says that the host is not connected.
- Tool results are cut to a token budget. Log lines go through the secret redactor.
- The model proposes the same target twice: the plan has it once.

## Requirements

- **FR-001**: Gantry MUST use only the on-device model (`SystemLanguageModel.default`). It MUST
  NOT send the question or host data to other services.
- **FR-002**: Gantry MUST check `SystemLanguageModel.default.availability` and the setting
  before each question, and MUST show the reason when it cannot ask.
- **FR-003**: Read-only tools: list containers, read logs, read container settings, read disk
  use, list images, list volumes. Each call MUST add a source to the answer.
- **FR-004**: The model MUST propose changes only in the `actions` field of its structured
  reply. Gantry records each proposal and changes nothing. (A "propose" tool was tried first:
  the on-device model described the plan in text and did not call the tool.)
- **FR-005**: Gantry MUST resolve each proposal against the current lists into exact targets
  (name and id) and MUST drop targets that do not exist or that the action does not apply to.
- **FR-006**: Steps run only after the user clicks Run. Remove steps MUST use the shared
  `DestructiveAction` confirmation.
- **FR-007**: The prompt MUST fit the context window: the host summary is cut to a budget,
  tool results are cut to a budget, and logs are redacted and capped.
- **FR-008**: The ⌘K palette MUST show an "Ask Gantry" row for the typed text, and the app MUST
  have an Ask Gantry window (the palette row and the palette command "Ask Gantry…" open it).
- **FR-009**: Every new string MUST be in the catalogs in 28 languages.

## Success Criteria

- **SC-001**: On this Mac (Apple `container` 1.7.1, macOS 27.2, Apple Intelligence on), "list
  the running containers" gives an answer with a source, and "stop container X" gives a plan
  with one step for X and does not stop X before Run.
- **SC-002**: Unit tests cover the tool routing and the plan building with a fake model session,
  and the prompt building and truncation.
