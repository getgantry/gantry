<!-- STE deviation: spec-kit template headings, type names, JSON keys and CLI flags stay verbatim. -->
# Implementation Plan: Open a Folder as a Dev Container

**Branch**: `feat/dev-containers` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary

AppCore gets the folder `DevContainer/`:

- `JSONC`: removes comments and trailing commas outside strings, then `JSONSerialization`.
  Errors give the line number.
- `DevContainerConfig`: the typed configuration. Lifecycle commands are a string, an array or
  an object (`DevContainerCommand`). Unknown keys go to a list for the notes.
- `DevContainerLocator`: finds the configuration file in a folder (FR-001). The file system
  is behind a small protocol.
- `DevContainerVariables`: replaces `${localWorkspaceFolder}` and the other variables.
- `DevContainerPlan`: makes a `ContainerRecipe`, an `ImageBuildSpec` or an image reference,
  the lifecycle steps and the notes for one folder and one host kind. `runArgs` go through
  `RunCommandParser.parseArguments(_:)`, a new entry point of the existing parser.
- `DevContainerRunner` (`@MainActor`): pull or build, find an earlier container by the
  `devcontainer.local_folder` label, create and start, then exec each lifecycle step and
  stream its output. The engine is behind the protocol `DevContainerEngine`. `HostSession`
  conforms to it; tests use a fake.
- `DevContainerLinks`: the `vscode://` attached-container URL.

The exec of a lifecycle step is `/bin/sh -c "cd <folder> && export K=… && <command>"`,
because the Apple transport ignores `WorkingDir` and `Env` of an exec. The output is the
Docker multiplexed stream, which `DockerLogDemuxer` splits into lines.

The app gets `DevContainerSheet` (configuration summary, host picker, Start, the log, Open in
VS Code and Open Terminal), File > Open Dev Container…, the folder drop on the window, and a
`public.folder` document type with the rank `Alternate` so that a folder drop on the Dock
icon reaches `application(_:open:)`. A new `OperationKind.devContainer` gives Activity an
icon. Debug link `debug/devcontainer?path=…` opens the sheet for UI checks.

## Constitution Check

- Principle I: one sheet like Build Image, with `Form` sections and `ContentUnavailableView`
  for errors. The File menu item and the drop follow the Dockerfile flow.
- Principle II: parser, locator, variables, plan and runner are in AppCore with Swift
  Testing tests. Fixtures are the examples of the devcontainers spec and the
  `devcontainers/templates` repository.
- Principle III: no new tool. The feature works with Apple `container` only. Docker is
  optional (local socket only).
- Principle IV: Gantry never runs a configuration command on the Mac (`initializeCommand`
  is listed, not run). No container is removed: a second start reuses the container.
- Principle V: all new strings are in the catalogs in 28 languages.
