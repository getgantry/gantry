<!-- STE deviation: spec-kit template headings, product names, Swift names, CLI flags, API paths and file paths stay verbatim. -->
# Implementation Plan: Clone, Export, Import and Copy Volumes

**Branch**: `feat/volume-clone-import` (stacked on `feat/volume-backups`, PR #87) | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary

All four operations move one tar byte stream from a reader to a writer. The stream layer of the spec 019 fix (T022) is the base: `ArchiveReading`, `ArchiveWriting` and `ArchivePump` in `Packages/AppCore/Sources/AppCore/Storage/VolumeArchiveIO.swift`. Each write finishes before the next read, so at most one chunk (1 MB) is in memory on the way.

| Side | Docker host (local or SSH) | Apple `container` host |
| --- | --- | --- |
| Read a volume | Unstarted helper with the volume at `/from` (read-only), `GET /containers/{id}/archive?path=/from/.` (spec 019) | `container run --rm -v vol:/from:ro alpine tar -cf - -C /from .`, stdout read with `StreamingProcess` (spec 019 T022) |
| Write a volume | Unstarted helper with the volume at `/to`, `PUT /containers/{id}/archive?path=/to` with a streamed, chunked body. The engine reads plain and gzip tar | `container run --rm -i -v vol:/to alpine sh -c '<empty check>; tar -x[z]f - -C /to'`, stdin written with `StreamingProcess` |
| File on this Mac | `FileArchiveReader`, `FileArchiveWriter` (with `GzipEncoder`, zlib, gzip level 6) | same |

- Clone (same host): `createVolume`, then the helper job `VolumeTransferPlan.copy` of spec 004 (`cp -a /from/. /to/`). The data does not come through the Mac.
- Export: reader of the host → `FileArchiveWriter(gzip: true)` into `<file>.partial`, then a rename.
- Import: `FileArchiveReader` → writer of the host. Gzip is found from the first two bytes (`1f 8b`). Docker: the engine unpacks gzip. Apple: the `z` flag.
- Copy: reader of the source host → writer of the target host.
- Empty check: a new volume is empty. For an existing volume: on Apple hosts the import script exits with 3 when `/to` holds names other than `lost+found`. On Docker hosts Gantry reads the archive of `/to/.` with `TarEntryScanner` and stops at the first entry that is not `./` or `./lost+found…`.
- Cleanup: when the operation made the target volume, a failure or a cancel removes it. A partial file is removed.

### DockerKit

- `DockerTransport.upload(_:body:)`: a request with a streamed body. Default: throws "not supported".
  - `UnixSocketTransport`: AsyncHTTPClient `.stream(…, length: .unknown)` (chunked).
  - `SSHDialStdioTransport` (SSHKit): its own tunnel; the head with `Transfer-Encoding: chunked` (`HTTP1RequestSerializer.serializeHead`), chunks with `HTTP1ChunkEncoder`, then the response is parsed to its end.
- `DockerClient.uploadArchive(containerID:path:stream:)`.

### AppCore

- `VolumeArchiveIO.swift` (extend): `AppleArchiveWriter`, `DockerArchiveReader`, `DockerArchiveWriter`, `ByteChannel` (one slot, for the upload body), `FileArchiveReader`, `FileArchiveWriter(gzip:)`, `VolumeCopyError`.
- `GzipEncoder.swift`: streaming gzip with zlib (`deflateInit2`, window bits 31).
- `TarEntryScanner.swift`: incremental tar header parser for the empty check.
- `VolumeTransfer.swift`: `streamIn(into:gzip:)`, `HelperJob.appleArguments(name:interactive:)`, `VolumeTransferPlan.exportArchiveName(for:)` (`<volume>-<yyyyMMdd-HHmmss>.tar.gz`), `isGzip(_:)`.
- `HostSession+VolumeCopy.swift`: `cloneVolume`, `exportVolumeArchive(_:to:progress:)`, `importVolumeArchive(file:into:progress:)`, `copyVolume(_:to:as:progress:)`, `archiveReader(for:)`, `archiveWriter(for:gzip:)`, `prepareTarget(name:)`.
- `VolumeCopyNames`: name validation (the rule of Docker volume names) and "taken" check.

### App

- `VolumeListView`: menu items "Clone…", "Export as .tar.gz…", "Copy to Host…" for each volume; "Import Volume…" in the toolbar menu. For all host kinds.
- `App/Views/Volumes/VolumeCopySheets.swift`: one small sheet with a name field (clone, import), a host picker (copy). Thin views; the work goes to `LongOperationRunner.run(.storage, …)`, so it shows in Activity and the menu bar. Progress: `OperationProgress.bytes` (total = the `df` size when known).

## Research decisions

- **Stream, not temporary files.** Alternative: export to a file on this Mac, then import. Rejected: it needs free space on the Mac and doubles the time.
- **Apple stdout/stdin, not a folder mount.** A folder mount on an external disk needs a sandbox extension (spec 019 T022). Live check 2026-12-02: `container run … tar -cf -` gives a byte-exact archive on stdout (md5 of a 3 MB random file matched), and `container run -i … tar -xzf -` reads stdin.
- **Docker upload with chunked encoding.** The engine (Go `net/http`) accepts chunked bodies on `PUT /archive`, and the docs list gzip, bzip2 and xz as accepted input.
- **Backpressure.** The Apple reader reads stdout on demand (pipe backpressure). The upload pulls from `ByteChannel` one chunk at a time. The SSH tunnel write waits for each write. Known limit: the push streams of `UnixSocketTransport.stream` and of the SSH tunnel do not slow the Docker engine down; when the writer is slower than such a reader, chunks can queue in memory. A local Docker socket as reader is faster than any writer only for copy to a slow host; this case is noted in the tasks as a follow-up.
- **MCP.** The MCP server has no volume-data tools and uses its own session manager; a tool that writes files on this Mac needs its own design. Not added.

## Constitution Check

- I (HIG): standard sheets with `Form`, menu items in the existing volume menu, progress in the existing Activity UI.
- II (logic in packages): streams, gzip, tar scan, plans and the host operations are in AppCore and DockerKit with Swift Testing tests (fakes for readers and writers, a byte-level test for gzip, chunk encoder tests). Views only start operations.
- III (no required dependencies): uses the `alpine` helper image of spec 004 and `container run -i`, which apple/container 1.7.1 has. zlib is part of macOS.
- IV (data safety): the source is read-only. Gantry deletes only the volume or the file that the same operation made, after a failure or cancel. No secrets.
- V (strings): all new strings in the catalogs with 28 languages.

## Files

- `Packages/DockerKit/Sources/DockerKit/Transport/{DockerTransport,UnixSocketTransport,HTTP1Codec}.swift`, `Packages/DockerKit/Sources/DockerKit/Endpoints/Archive.swift`
- `Packages/SSHKit/Sources/SSHKit/SSHDialStdioTransport.swift`
- `Packages/AppCore/Sources/AppCore/Storage/{VolumeArchiveIO,GzipEncoder,TarEntryScanner,VolumeTransfer,HostSession+VolumeCopy}.swift`
- Tests in `Packages/AppCore/Tests/AppCoreTests/VolumeCopyTests.swift`, `Packages/DockerKit/Tests/DockerKitTests/ChunkedUploadTests.swift`
- `App/Views/Volumes/VolumeListView.swift`, `App/Views/Volumes/VolumeCopySheets.swift`
- `App/Localizable.xcstrings`, `Packages/AppCore/Sources/AppCore/Resources/Localizable.xcstrings`
