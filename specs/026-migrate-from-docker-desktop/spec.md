<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, API paths, file paths and CLI flags stay verbatim. -->
# Feature Specification: Move from Docker Desktop or OrbStack

**Feature Branch**: `feat/migrate` (stacked on `feat/volume-clone-import`, PR #91)
**Created**: 2026-12-02
**Status**: Implemented. The live check T020 passed on 2026-12-03 (see tasks.md).

**Input**: User description: "A 'Move from Docker Desktop or OrbStack' assistant, from the welcome card and the File menu. It finds Docker Desktop, OrbStack, Colima and Rancher Desktop by app bundles, sockets and `~/.docker/contexts`, also when the app does not run. Step 1: add each Docker context as a Gantry host, skip duplicates. Step 2 (optional): copy the selected images and volumes from that Docker engine to an Apple `container` host, with progress in Activity. Step 3: show the Compose projects and how to run them in Gantry. No step deletes data from the source."

## User Scenarios and Testing

### User Story 1 - Find the old Docker tools and add them as hosts (Priority: P1)

A user moves from Docker Desktop to Gantry. The user opens "Move from Docker Desktop or
OrbStack…" in the File menu, or clicks the welcome card on the dashboard. Gantry shows each
Docker tool that it found on this Mac and why (app, socket, context). The user clicks "Add
Hosts" to add one host for each Docker context that Gantry can connect to. Gantry marks a
context that is already a Gantry host as "Already added" and skips it.

**Why this priority**: Gantry reads the images, volumes and Compose projects of the old
engine through a host. This step alone already helps a user who keeps both tools.

**Independent Test**: Point the detection at a fixture home folder that has
`Applications/OrbStack.app`, `.orbstack/run/docker.sock` and a context `orbstack` in
`.docker/contexts`. The assistant shows OrbStack with the three items. "Add Hosts" adds one
host. A second run shows the host as already added.

**Acceptance Scenarios**:

1. **Given** Docker Desktop is installed but does not run, **When** the assistant opens,
   **Then** it shows Docker Desktop with "App installed" and the context `desktop-linux`, and
   it marks the engine as "Not running".
2. **Given** a context `orbstack` with `unix:///Users/u/.orbstack/run/docker.sock`, **When**
   the user adds hosts, **Then** Gantry adds a local Docker host "OrbStack" with that socket.
3. **Given** a context with an `ssh://` endpoint, **When** the user adds hosts, **Then** Gantry
   adds an SSH host with the user, host and port of the context.
4. **Given** a Gantry host that already uses the same socket (also through a symbolic link)
   or the same SSH user, host and port, **When** the assistant opens, **Then** the row shows
   "Already added" and Gantry does not add a second host.
5. **Given** a context with an endpoint that Gantry cannot use (`tcp://`, `npipe://`),
   **When** the assistant opens, **Then** the row shows the reason and the add box is off.
6. **Given** no Docker tool on the Mac, **When** the assistant opens, **Then** it says that it
   found nothing and how to add a host by hand.

### User Story 2 - Copy images and volumes to an Apple host (Priority: P2)

The user selects a Docker host as the source and an Apple `container` host as the target.
Gantry lists the tagged images and the volumes of the source with their sizes. The user
selects some and clicks "Copy". Each image and each volume is one operation in Activity with
its progress. Gantry streams the data from the source engine into the target. It does not
write a file on this Mac.

**Why this priority**: Images and volumes hold the user's work. Without a copy, the user must
pull or rebuild everything and loses volume data.

**Independent Test**: With the SSH host `nettop.local` as the source and this Mac's Apple
host as the target, copy a tagged `alpine` image and a small test volume. The image shows in
the Apple image list. The volume holds the same files. The source still has both.

**Acceptance Scenarios**:

1. **Given** a Docker source and an Apple target, **When** the user copies an image,
   **Then** Gantry reads the image archive from the source engine and loads it on the target
   in one stream, and Activity shows the bytes moved.
2. **Given** the target already has an image with the same reference, **When** the list shows,
   **Then** the row says "On the target" and is not selected by default.
3. **Given** a volume name that the target already has, **When** the user copies it,
   **Then** the operation fails with a clear message and does not change the target volume.
4. **Given** the image architecture differs from the Mac (for example `amd64` from a Linux
   server), **When** the list shows, **Then** the row shows the architecture so the user knows
   that the image runs under emulation.
5. **Given** a copy fails or the user cancels it, **When** the operation ends, **Then** the
   source is unchanged and a volume that the copy made on the target is removed.
6. **Given** any step, **When** it runs, **Then** Gantry does not stop, remove or change
   anything on the source.

### User Story 3 - Run the Compose projects in Gantry (Priority: P3)

The last step lists the Compose projects of the source: the project name, its services, the
folder and the Compose files. For each project, Gantry tells the user how to start it on the
Apple host: "Open Compose File…" with the file, then select the Apple host. When the file
exists on this Mac, an "Open" button starts that flow.

**Why this priority**: Compose projects are how most users start their containers. The files
stay on the disk, so a short guide is enough.

**Independent Test**: On a source with one Compose project, the step shows the project, its
services and the path of `compose.yaml`. "Open" opens the Compose Up sheet with that file.

**Acceptance Scenarios**:

1. **Given** containers with the label `com.docker.compose.project`, **When** the step
   shows, **Then** each project shows once with its services in name order.
2. **Given** the Compose file is not on this Mac (an SSH source), **When** the step shows,
   **Then** the row says that the file is on the other host and shows its path.
3. **Given** no Compose projects, **When** the step shows, **Then** it says so.

### Edge Cases

- The source engine does not run. The copy step says "Start <tool> to copy its images and
  volumes" and keeps Copy off. Steps 1 and 3 still work (step 3 shows nothing).
- There is no Apple host. The copy step says that it needs an Apple `container` host.
- Colima with more than one profile: one entry for each profile socket.
- `/var/run/docker.sock` is a link to the socket of one tool: Gantry counts it for that tool and
  does not add a second host for it.
- An image with no tag (`<none>`) cannot be loaded by name and is not listed.
- The default `default` context is not a host to add (it is the local environment).

## Requirements

### Functional Requirements

- **FR-001**: Gantry MUST find Docker Desktop, OrbStack, Colima and Rancher Desktop from their
  app bundles (or the `colima` program), their Docker sockets and the contexts in
  `~/.docker/contexts`, without starting them.
- **FR-002**: The assistant MUST open from the File menu ("Move from Docker Desktop or
  OrbStack…") and from a welcome card on the dashboard. The card shows only when Gantry found
  a tool, and the user can close it for good.
- **FR-003**: Step 1 MUST add one Gantry host for each selected context and MUST NOT add a
  host whose engine is already in the host list (same resolved socket path, or same SSH user,
  host and port).
- **FR-004**: Step 2 MUST copy each selected image from a Docker source to an Apple target
  as one stream (no file on this Mac) and each selected volume with the volume copy of spec 022.
- **FR-005**: Every copy MUST be an operation in Activity with progress and Cancel.
- **FR-006**: Step 3 MUST list the Compose projects of the source with services, folder and
  files, and give the steps to run each one in Gantry.
- **FR-007**: No step may delete, stop or change data on the source.
- **FR-008**: All new texts MUST be in the String Catalogs in all 28 languages.
- **FR-009**: Detection MUST be testable with a fixture folder (a test seam for the home
  folder and the app folders), so tests do not read the user's real files.

### Key Entities

- **Docker tool**: Docker Desktop, OrbStack, Colima or Rancher Desktop, with the evidence that
  Gantry found (app, socket, context) and whether its socket is there.
- **Host candidate**: a context that Gantry can add as a host: name, endpoint, the tool it
  belongs to, and whether a Gantry host already has it.
- **Copy item**: one image reference or one volume name, with its size and its state on the
  target.
- **Compose project summary**: name, services, folder and files of a project on the source.

## Success Criteria

### Measurable Outcomes

- **SC-001**: A user with Docker Desktop has a working Gantry host for it in 3 clicks or
  fewer after the assistant opens.
- **SC-002**: A second run of step 1 adds 0 hosts.
- **SC-003**: A copied image starts on the Apple host, and a copied volume holds the same files
  (checked by a checksum).
- **SC-004**: After all steps, the source has the same images, volumes and containers as
  before.

## Assumptions

- Docker Desktop, OrbStack, Colima and Rancher Desktop were removed from the development Mac
  on purpose. Detection is tested with fixture folders, and the copy is tested with the SSH
  Docker host `nettop.local` as the source.
- "Welcome" is the dashboard: Gantry has no separate welcome window. The card is the welcome
  entry point.
- The copy goes only from a Docker host to an Apple host. Copies between two Docker hosts are
  out of scope (the volume menu of spec 022 does that for volumes).
- `container image load` reads an archive from stdin (checked on CLI 1.7.1 with
  `docker save` output of Docker 29).
- This branch is stacked on PR #91 (spec 022), which has the volume streams.
