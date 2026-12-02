<!-- STE deviation: spec-kit template headings, task format, product names, JSON keys, URIs and CLI flags stay verbatim. -->
# Feature Specification: Open a Folder as a Dev Container

**Feature Branch**: `feat/dev-containers`
**Created**: 2026-12-02
**Status**: Implemented

## User Scenarios and Testing

### User Story 1 - Open a dev container folder (Priority: P1)

A user has a project folder with `.devcontainer/devcontainer.json` or `.devcontainer.json`.
The user chooses File > Open Dev Container…, or drops the folder on the Gantry window or on
the Dock icon. Gantry reads the configuration and shows a sheet: the image or the
Dockerfile, the ports, the mounts, the environment, the commands that run after create and
after start, and the settings that Gantry does not use.

**Why this priority**: Many repositories ship a dev container configuration. Today the
user must translate it into a `docker run` command by hand, or use VS Code and Docker
Desktop.

**Independent Test**: Open a folder with the official "image" example. The sheet shows the
image, the workspace folder `/workspaces/<folder>` and the post-create command.

**Acceptance Scenarios**:

1. **Given** a folder with `.devcontainer/devcontainer.json`, **When** the user opens it,
   **Then** Gantry reads that file. **Given** only `.devcontainer.json`, **Then** Gantry
   reads that file. **Given** only `.devcontainer/<name>/devcontainer.json` files, **Then**
   Gantry reads the first one by name and tells the user which one.
2. **Given** a file with `//` and `/* */` comments and trailing commas (JSONC), **When**
   Gantry reads it, **Then** the file parses.
3. **Given** a folder with no configuration, **When** the user drops it, **Then** Gantry
   keeps the behavior of today (a Dockerfile in the folder opens Build Image; else "Not a
   Dockerfile"). File > Open Dev Container… tells the user that the folder has no
   configuration.
4. **Given** a configuration with `features`, **When** the sheet shows, **Then** it lists
   the features and says that Gantry does not install features yet.
5. **Given** a configuration with `dockerComposeFile`, **Then** Gantry says that Compose
   dev containers are not supported and does not start.

### User Story 2 - Create and start the dev container (Priority: P1)

The user selects a host (an Apple `container` host or the local Docker host) and chooses
Start. Gantry pulls the image or builds the Dockerfile, creates the container with the
project folder mounted at the workspace folder, starts it, and runs the lifecycle
commands. The progress and the command output show in Activity.

**Independent Test**: On an Apple host, start the "image" example. A container runs, the
project files are in `/workspaces/<folder>`, and the output of `postCreateCommand` is in
Activity.

**Acceptance Scenarios**:

1. **Given** `image`, **When** the image is not on the host, **Then** Gantry pulls it.
2. **Given** `build.dockerfile`, `build.context` and `build.args`, **Then** Gantry builds
   the image with the same build as Build Image. Both paths are relative to the folder of
   `devcontainer.json`.
3. **Given** `forwardPorts` and `appPort` numbers, **Then** each port is published on the
   same host port. A `"service:port"` entry is listed as not used.
4. **Given** `containerEnv`, `mounts`, `workspaceMount` and `workspaceFolder`, **Then** the
   container gets them. Without `workspaceMount`, the folder is bind-mounted at
   `/workspaces/<folder name>`.
5. **Given** `runArgs`, **Then** the flags that the New Container form supports
   (`-p`, `-e`, `-v`, `--mount`, `--label`, `--network`, `--cpus`, `--memory`, `--user`,
   `--name` and others) are used, and the other flags are listed as not used.
6. **Given** `onCreateCommand`, `updateContentCommand`, `postCreateCommand` and
   `postStartCommand` (string, array or object form), **Then** Gantry runs them in that
   order in the workspace folder with `remoteEnv` set, and shows their output in Activity.
7. **Given** a lifecycle command that fails, **Then** the operation fails with the exit
   code, and the container stays for the user to examine.
8. **Given** a container from an earlier start of the same folder, **When** the user starts
   again, **Then** Gantry starts that container and runs `postStartCommand` only. It does
   not remove or recreate the container.
9. **Given** `overrideCommand` is not `false`, **Then** the container runs a command that
   keeps it running, so that an image such as `ubuntu` does not stop at once.

### User Story 3 - Open the dev container (Priority: P2)

When the container runs, the sheet shows "Open in VS Code" and "Open Terminal".

**Acceptance Scenarios**:

1. **Given** the local Docker host and an app that opens `vscode://` URLs, **When** the
   user chooses "Open in VS Code", **Then** Gantry opens
   `vscode://vscode-remote/attached-container+<hex of {"containerName":"/<name>"}><workspace folder>`.
2. **Given** an Apple host, **Then** the sheet says that VS Code cannot attach to Apple
   containers, and offers "Open Terminal" only.
3. **Given** any host, **When** the user chooses "Open Terminal", **Then** Gantry shows the
   container on its Terminal tab.

### Edge Cases

- A file that is not valid JSONC shows the parse error with the line number.
- `image` and `build` both missing: Gantry says that the configuration has no image.
- A Dockerfile outside the build context: Gantry shows an error before the build.
- An SSH Docker host is not offered, because the project folder is on this Mac.
- `${localWorkspaceFolder}`, `${localWorkspaceFolderBasename}`,
  `${containerWorkspaceFolder}`, `${containerWorkspaceFolderBasename}`, `${localEnv:NAME}`
  and `${localEnv:NAME:default}` are replaced. `${containerEnv:NAME}` in `remoteEnv` reads
  the variable in the container.
- `initializeCommand` runs on the Mac in the devcontainers CLI. Gantry does not run it and
  says so. `postAttachCommand` is not run.

## Requirements

- **FR-001**: Gantry MUST find the configuration in `.devcontainer/devcontainer.json`,
  `.devcontainer.json` or `.devcontainer/<name>/devcontainer.json`, in that order.
- **FR-002**: Gantry MUST parse JSONC: line comments, block comments and trailing commas.
- **FR-003**: Gantry MUST use `image`, `build.dockerfile`, `build.context`, `build.args`,
  `build.target`, `forwardPorts`, `appPort`, `containerEnv`, `remoteEnv`, `mounts`,
  `workspaceFolder`, `workspaceMount`, `runArgs`, `overrideCommand`, `containerUser`,
  `name` and the lifecycle commands of User Story 2.
- **FR-004**: Gantry MUST read `runArgs` with the parser of "Paste docker run", and list the
  flags that the parser does not use.
- **FR-005**: Gantry MUST list each setting that it does not use (`features`,
  `initializeCommand`, `postAttachCommand`, `customizations`, `hostRequirements`,
  `remoteUser` and others) in the sheet before the start.
- **FR-006**: Gantry MUST run the pull or build, the create and the lifecycle commands as one
  operation in Activity, with the command output in its log.
- **FR-007**: Gantry MUST label the container with `devcontainer.local_folder` and
  `devcontainer.config_file`, so that the next start finds it.
- **FR-008**: Gantry MUST offer only Apple `container` hosts and the local Docker host.
- **FR-009**: "Open in VS Code" MUST show only on Docker hosts and only when an app opens
  `vscode://` URLs.
- **FR-010**: Gantry MUST NOT run a command on the Mac from the configuration.

## Key Entities

- **Dev container configuration**: the parsed `devcontainer.json`.
- **Dev container plan**: the image or build, the container recipe, the lifecycle steps and
  the notes, for one folder and one host.

## Success Criteria

- **SC-001**: The parser reads every example configuration in the test fixtures (official
  devcontainers spec and template examples) with no error.
- **SC-002**: On this Mac (Apple `container` 1.7.1), the "image" example starts, and the
  output of `postCreateCommand` shows in Activity.
- **SC-003**: The user gets from a dropped folder to a terminal in the container with two
  clicks after the drop (Start, Open Terminal).

## Assumptions

- The project folder is on this Mac. Remote Docker hosts would need the folder on the
  remote host, so they are out of scope.
- Features, Compose dev containers and `remoteUser` are out of scope for this change.
- On Apple hosts, an exec cannot set a working directory or environment, so Gantry runs each
  lifecycle command through `/bin/sh -c` with `cd` and `export`.
