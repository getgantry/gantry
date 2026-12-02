<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, file names and paths stay verbatim. -->
# Feature Specification: Clone, Export, Import and Copy Volumes

**Feature Branch**: `feat/volume-clone-import`
**Created**: 2026-12-02
**Status**: Implemented (live checks: see tasks.md)

**Input**: For Docker hosts (local and over SSH) and Apple `container` hosts, a volume can be cloned on the same host, exported to a `.tar.gz` file, imported from a `.tar` or `.tar.gz` file into a new or empty volume, and copied to another host. Reuse the helper paths of spec 019.

## User Scenarios and Testing

### User Story 1 - Clone a volume on the same host (Priority: P1)

A user opens the menu of a volume and selects "Clone…". The user types a name for the new volume. Gantry makes the new volume and copies all files, with owners and modes, into it. The source volume does not change.

**Why this priority**: A copy before a risky change (an upgrade of a database) is the most frequent need.

**Independent Test**: Clone a test volume on the Apple host and on `nettop.local`. The new volume has the same files and the same checksums.

**Acceptance Scenarios**:

1. **Given** a volume, **When** the user clones it with a new name, **Then** the new volume has all files of the source.
2. **Given** a name that a volume on the host already has, **When** the user types it, **Then** Gantry does not start and tells the user that the name is taken.
3. **Given** the copy fails, **When** the operation ends, **Then** Gantry removes the new volume and shows the error.

### User Story 2 - Export a volume to a .tar.gz file (Priority: P1)

A user selects "Export as .tar.gz…", selects a file name on this Mac, and Gantry writes the compressed archive. This works on hosts over SSH too, because the data comes through the connection of Gantry.

**Independent Test**: Export a test volume of `nettop.local` and of the Apple host. `tar -tzf` lists the files of the volume.

**Acceptance Scenarios**:

1. **Given** a volume on any host kind, **When** the export ends, **Then** the file is a gzip-compressed tar with entries `./…`.
2. **Given** the export fails or the user cancels, **When** the operation ends, **Then** no partial file stays.

### User Story 3 - Import an archive into a new or empty volume (Priority: P1)

A user selects "Import Volume…" in the volume list, selects a `.tar` or `.tar.gz` file and types a volume name. When no volume has the name, Gantry makes it. When a volume has the name, it must be empty, or Gantry refuses.

**Independent Test**: Import the file of User Story 2 into a new volume on the other host kind. The files and checksums are the same.

**Acceptance Scenarios**:

1. **Given** a name that no volume has, **When** the import ends, **Then** the new volume holds the files of the archive.
2. **Given** an existing volume with files, **When** the user imports into it, **Then** Gantry refuses with "The target volume is not empty" and changes nothing.
3. **Given** an existing empty volume, **When** the user imports into it, **Then** the import succeeds.
4. **Given** the import into a new volume fails, **When** the operation ends, **Then** Gantry removes the new volume.

### User Story 4 - Copy a volume to another host (Priority: P2)

A user selects "Copy to Host…", selects another connected host and types a name (the default is the same name). Gantry streams the archive of the source into a new volume on the target host. No file is written on this Mac.

**Independent Test**: Copy a test volume from the Apple host to `nettop.local` and back. The files and checksums are the same.

**Acceptance Scenarios**:

1. **Given** two connected hosts, **When** the copy ends, **Then** the target host has a new volume with the files of the source.
2. **Given** the target name exists on the target host, **When** the user selects it, **Then** Gantry refuses before it starts.
3. **Given** the copy fails, **When** the operation ends, **Then** Gantry removes the volume that it made on the target host.

### User Story 5 - See the progress (Priority: P2)

Each clone, export, import and copy is an operation in Activity and in the menu bar. It shows the bytes moved (and the size of the source when Gantry knows it). The user can cancel it.

## Edge Cases

- An Apple volume that a running container uses cannot attach to a helper (one volume per running VM). The operation fails with the CLI error.
- Volumes of Apple hosts hold `lost+found`. An existing volume that holds only `lost+found` counts as empty.
- An archive with a bad gzip or tar format: the helper fails, and Gantry removes the new volume.
- A file on an external disk without access: the macOS access check of spec 004 runs first, because Gantry reads and writes the file itself.
- The size of the source is not known (no `df` data): progress shows only the bytes moved.
- A slow target (a host over SSH) slows the source; data does not collect in memory.

## Requirements

- **FR-001**: Gantry MUST clone a volume into a new volume on the same host, for Docker (local and SSH) and Apple hosts.
- **FR-002**: Gantry MUST export a volume to a gzip-compressed tar file on this Mac, for all host kinds. Entries MUST be `./…`, so the import of spec 004 and of this spec read the file.
- **FR-003**: Gantry MUST import a `.tar` or `.tar.gz` file into a new volume, or into an existing volume that holds no files other than `lost+found`.
- **FR-004**: Gantry MUST copy a volume into a new volume on another host by streaming the archive, without a file on this Mac.
- **FR-005**: Gantry MUST NOT hold a full archive in memory. At most a few chunks of 1 MB each are in memory at a time.
- **FR-006**: When an operation fails or is cancelled, Gantry MUST remove the volume or the file that it made for that operation, and MUST NOT change the source.
- **FR-007**: Each operation MUST show in Activity and in the menu bar with the bytes moved, and MUST be cancellable.
- **FR-008**: All new strings MUST be in the String Catalogs with 28 languages.

## Success Criteria

- **SC-001**: A clone of a test volume on the Apple host and on `nettop.local` has the same file checksums as the source.
- **SC-002**: A `.tar.gz` export of a volume of `nettop.local` (over SSH) is listed by `tar -tzf` on this Mac.
- **SC-003**: The export of SC-002 imports into a new volume on the Apple host with the same checksums.
- **SC-004**: A copy from the Apple host to `nettop.local` gives a volume with the same checksums.

## Assumptions

- The helper image is the `alpine` image of spec 004.
- The export uses gzip level 6 on this Mac. The Docker engine reads gzip archives on upload. On Apple hosts the helper unpacks with `tar -xzf`.
- MCP tools are not added: the MCP server of Gantry has no tools for volume data now, and a tool that writes files on this Mac needs its own design.
