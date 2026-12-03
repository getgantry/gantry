<!-- STE deviation: spec-kit template headings, task format, product names, Swift names, CLI flags and paths stay verbatim. -->
# Tasks: Clone, Export, Import and Copy Volumes

**Input**: `/specs/022-volume-clone-import/`

**Tests**: Swift Testing in DockerKit, SSHKit and AppCore (constitution principle II). Live checks on this Mac (Apple `container`) and on `nettop.local` (Docker over SSH) with the prefix `vc-`.

## Phase 1: Setup

- [x] T001 Set `.specify/feature.json` to `specs/022-volume-clone-import`; build output in `/Volumes/SanDisk2Tb/builds/gantry-031/volume-clone/`

## Phase 2: Streamed upload (foundation)

- [x] T002 Add `DockerTransport.upload(_:body:)` with a default that throws, `HTTP1RequestSerializer.serializeHead(_:chunked:)` and `HTTP1ChunkEncoder` in Packages/DockerKit/Sources/DockerKit/Transport/
- [x] T003 Implement `upload` in `UnixSocketTransport` (chunked body) and in `SSHDialStdioTransport` (own tunnel, chunked)
- [x] T004 Add `DockerClient.uploadArchive(containerID:path:stream:)` in Packages/DockerKit/Sources/DockerKit/Endpoints/Archive.swift
- [x] T005 Tests: chunk encoder and chunked head in Packages/DockerKit/Tests/DockerKitTests/ChunkedUploadTests.swift

## Phase 3: Stream layer (US1–US4)

- [x] T006 Add `GzipEncoder` (zlib, streaming) in Packages/AppCore/Sources/AppCore/Storage/GzipEncoder.swift
- [x] T007 Add `TarEntryScanner` (incremental headers, empty check that ignores `lost+found`) in Packages/AppCore/Sources/AppCore/Storage/TarEntryScanner.swift
- [x] T008 Add `AppleArchiveWriter`, `DockerArchiveReader`, `DockerArchiveWriter`, `ByteChannel`, `FileArchiveReader`, gzip in `FileArchiveWriter`, `VolumeCopyError` in Packages/AppCore/Sources/AppCore/Storage/VolumeArchiveIO.swift
- [x] T009 Add `VolumeTransferPlan.streamIn(into:gzip:)`, `HelperJob.appleArguments(name:interactive:)`, `exportArchiveName(for:)`, `isGzip(_:)`, `VolumeCopyNames` in Packages/AppCore/Sources/AppCore/Storage/VolumeTransfer.swift
- [x] T010 Add `HostSession.cloneVolume`, `exportVolumeArchive`, `importVolumeArchive`, `copyVolume` with cleanup of the target on failure in Packages/AppCore/Sources/AppCore/Storage/HostSession+VolumeCopy.swift
- [x] T011 Tests: gzip round trip, tar scanner, byte channel, plans, names, writer cancel in Packages/AppCore/Tests/AppCoreTests/VolumeCopyTests.swift

## Phase 4: App (US1–US5)

- [x] T012 Add the menu items "Clone…", "Export as .tar.gz…", "Copy to Host…" and the toolbar item "Import Volume…" in App/Views/Volumes/VolumeListView.swift
- [x] T013 Add the sheets and the `LongOperationRunner` calls with byte progress in App/Views/Volumes/VolumeCopySheets.swift
- [x] T014 Add all new strings with 28 languages; `python3 scripts/check-localization.py` shows 0 problems

## Phase 5: Checks

- [x] T015 Run the DockerKit, SSHKit and AppCore tests (without the live suites): 369, 53 and 1029 passed
- [x] T016 Build the app (Debug)
- [x] T017 SC-001: clone on the Apple host and on `nettop.local`, same checksums (2026-12-02, Debug build driven by `debug/volume` links)
- [x] T018 SC-002: export of a `nettop.local` volume as `.tar.gz`, `tar -tzf` lists the files
- [x] T019 SC-003: import of that file into a new volume on the Apple host, same checksums
- [x] T020 SC-004: copy from the Apple host to `nettop.local`, same checksums; also `nettop.local` to Apple. A 300 MB copy over SSH raised the memory of Gantry by about 21 MB
- [x] T021 Import into a volume with files is refused and the volume does not change (Apple and `nettop.local`)
- [x] T022 Look at the menu items and sheets on the screen. Not done: the screen of this Mac was locked during the work, so no clicks were possible. The menu bar Activity row was checked with `debug/menubar` (shots in `/Volumes/SanDisk2Tb/builds/gantry-031/volume-clone/shots/`)
  - GUI check 2026-12-03, gui-checks/shots/022/02-context-menu.png to 11-after-import.png: context menu, Clone, Export as .tar.gz, Copy to Another Host (nettop), Import.
- [x] T023 Cancel: the operation stops, the target volume made by it is removed, and no helper stays (Apple and Docker). Fix found in the live check: stopping the `container run` process does not stop its VM, so a cancel also runs `container delete --force <helper>` from a detached task
- [x] T024 Add the debug link `debug/volume` (clone, export, import, copy) for checks without the sheets, with tests in AppLinkTests.swift and a line in docs/automation.md
- [ ] T025 Live check of the streamed upload over a local Docker socket (`UnixSocketTransport.upload`). Not done: this Mac has no Docker; the SSH path was checked on `nettop.local`
- [x] T026 Backpressure for the response streams of `UnixSocketTransport.stream` and of the SSH tunnel. Each stream goes through `BoundedByteQueue` (2 MB). While the queue is full, the producer waits. The AsyncHTTPClient body then stops the socket reads. The SSH exec channel has auto-read off and reads only when the queue has space, so the SSH window stops the remote side. Tests: `BoundedByteQueueTests` and `TunnelReadOnDemandTests`. One test has a slow consumer. In another test, a unix socket server sends 64 MB: while the client waited, the server wrote less than 16 MB. With the old code it wrote all 64 MB. Live on 2026-12-02: copy of a 1.2 GB volume from `nettop.local` to Apple, same md5. Peak RSS of the Debug app 190 MB (172 MB before the copy). Phys footprint stayed between 95 and 179 MB and did not grow with the bytes moved
