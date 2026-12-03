<!-- STE deviation: spec-kit template headings, task format, product names, API paths and CLI flags stay verbatim. -->
# Implementation Plan: Models Section for Docker Model Runner

**Branch**: `feat/model-runner` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary of the Change

DockerKit gets the folder `ModelRunner/`:

- `ModelRunnerModels.swift`: `ModelRunnerModel` (`GET /models`), `ModelPullMessage` (the JSON
  lines of `POST /models/create`), `ModelDeleteEntry` (`DELETE /models/{name}`) and the chat
  completion types. The pull parser also reads HTML-escaped lines (`&#34;`): DMR escapes the
  progress when the request has no `Accept: application/json`.
- `ModelRunnerTransport`: `execute` and `stream` of a `DockerRequest`. Two implementations:
  `PrefixedModelRunnerTransport` sends through the Engine `DockerTransport` with the
  `/exp/vDD4.40` prefix (Docker Desktop). `HTTPModelRunnerTransport` sends with an ephemeral
  `URLSession` to `http://127.0.0.1:<port>` (Docker Engine, local or through an SSH tunnel).
- `ModelRunnerClient`: list, pull (stream of messages), remove, chat. Errors are
  `ModelRunnerError` with the status and the text that DMR sends.
- `DockerClient.listContainers(labels:)` and `DockerClient.engineTransport`.

AppCore gets the folder `ModelRunner/`:

- `ModelRunnerRoute` and `ModelRunnerLocator`: Docker Desktop (from `OperatingSystem` of
  `GET /info`), or the controller container and its published port. A pure function with tests.
- `ModelRunnerEndpoints`: the URL for programs on the host and the URL for containers.
- `ModelPullTracker`: bytes done for each layer and the total, into `OperationProgress`.
- `HostSession+ModelRunner`: `modelRunner` state, detection after connect (Docker hosts
  only), `refreshModels`, `pullModel`, `removeModel`, `runModelPrompt`. For an SSH host the
  session opens one `SSHPortForward` to `127.0.0.1:<port>` and stops it on disconnect. A test
  seam replaces the transport. A Debug build reads `GANTRY_DEBUG_MODEL_RUNNER_URL` to point a
  Docker host at a DMR server somewhere else (only for UI checks).

The app gets `HostSection.models` (full width, shown when `session.supportsModels`),
`ModelsView` (list, detail with the endpoint box and the prompt test panel), `PullModelSheet`,
`ModelPullOperation` (Activity, kind `.pull`) and `DestructiveAction.Kind.removeModel`.

## Technical Context

- Swift 6, SwiftUI, macOS 26. Packages DockerKit, AppCore, SSHKit (existing `SSHPortForward`).
- Tests: Swift Testing with fixtures copied from a live DMR v1.2.11 server (2026-12-02).
- No new dependencies.

## Research

- **Route on Docker Desktop**: the Engine socket forwards `/exp/vDD4.40/...` to DMR
  (`inference.ExperimentalEndpointsPrefix`; docs example
  `curl --unix-socket ~/.docker/run/docker.sock localhost/exp/vDD4.40/engines/v1/chat/completions`).
  Gantry already holds that socket, so no TCP port is necessary.
- **Route on Docker Engine**: `docker-model-plugin` runs a controller container with the
  labels `com.docker.desktop.service=model-runner` and `com.docker.model-runner.role=controller`.
  It publishes port 12434 on `127.0.0.1` (and the bridge gateway). The Engine API does not
  proxy DMR. Alternative rejected: `docker exec` into the controller (needs a shell and curl in
  the image, slow, and no stream progress).
- **SSH hosts**: the existing `SSHPortForward` (direct-tcpip) reaches `127.0.0.1:12434` of the
  remote host, the same way as the published-port forwards.
- **Pull progress**: JSON lines `{"type","message","total","layer":{"id","size","current"},"mode"}`.
  `total` is the size of the model; each line has the bytes of one layer. Types: `progress`,
  `success`, `warning`, `error`. An `error` line can come after HTTP 200.
- **Errors**: DMR uses `http.Error`, so error bodies are plain text, not JSON.
- **Live check**: nettop has no DMR. The live client checks run against the real image
  `docker/model-runner:latest` under Apple `container` on this Mac (`-p 127.0.0.1:12434:12434`),
  which is the same server that the plugin starts on Docker Engine.

## Constitution Check

- Principle I: a full-width section with `HSplitView`, a `Table`, `ContentUnavailableView`
  for the empty and error states, and a sheet for the pull.
- Principle II: parsers, route detection, endpoints and progress are in DockerKit and AppCore
  with Swift Testing tests. Fixtures are copied from a live run. Network is behind
  `ModelRunnerTransport`.
- Principle III: DMR is optional. Without it the section is hidden and the host stays green.
  Apple hosts never show the section.
- Principle IV: the remove uses `DestructiveAction` (Touch ID gate). Prompts stay in memory and
  go only to the DMR of the host. DMR has no authentication, so Gantry sends no credentials.
- Principle V: all new strings are in the catalogs in 28 languages.

## Data Model

- `ModelRunnerModel`: `id`, `tags`, `created`, `config` (`format`, `quantization`,
  `parameters`, `architecture`, `size`, `context_size`). `size` is a text from DMR
  ("85.77 MiB"); Gantry shows it as it is.
- `ModelRunnerRoute`: `.desktop`, `.engine(port:)`, `.custom(URL)` (Debug override).
- `HostSession.ModelRunnerStatus`: `.unknown`, `.unavailable`, `.available(ModelRunnerRoute)`.

## Privacy

Prompts, answers and model names go only to the DMR of the selected host, through the
Engine socket or the SSH tunnel of that host.
