<!-- STE deviation: spec-kit template headings, product names, Swift names, CLI flags, API paths and file paths stay verbatim. -->
# Implementation Plan: Move from Docker Desktop or OrbStack

**Branch**: `feat/migrate` (stacked on `feat/volume-clone-import`, PR #91) | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary of the assistant

An assistant sheet with three steps. Detection, the host plan, the copy lists and the Compose
summary are pure functions in AppCore with fixture tests. The image copy is a new stream:
Docker `GET /images/get?names=<ref>` → stdin of `container image load`. The volume copy calls
`HostSession.copyVolume(_:to:as:progress:)` of spec 022. The views only show state and start
operations in Activity.

## Technical Context

**Language**: Swift 6 and SwiftUI. **Target**: macOS 26 minimum, Xcode 27 SDK.
**Primary Dependencies**: AppCore, DockerKit (no new packages)
**Storage**: `hosts.json` (new hosts), `UserDefaults` key `migrationCardDismissed`
**Testing**: Swift Testing in `Packages/AppCore/Tests/AppCoreTests/MigrationTests.swift`
**Target Platform**: macOS 26+
**Constraints**: the development Mac has no Docker. Fixture folders test the detection. The
copy test uses `nettop.local` (Docker 29.6.2) as the source

## Design

### Detection (`Packages/AppCore/Sources/AppCore/Migration/MigrationDetector.swift`)

`MigrationEnvironment` holds the home folder, the app folders (`/Applications`,
`~/Applications`), the program folders (`/opt/homebrew/bin`, `/usr/local/bin`) and the
system socket `/var/run/docker.sock`. `MigrationEnvironment.live` reads the test seam
`GANTRY_MIGRATION_HOME`: when it is set, all paths are below that folder.

| Tool | App or program | Sockets | Contexts |
| --- | --- | --- | --- |
| Docker Desktop | `Docker.app` | `~/.docker/run/docker.sock` | `desktop-linux` |
| OrbStack | `OrbStack.app` | `~/.orbstack/run/docker.sock` | `orbstack` |
| Colima | `colima` program, `~/.colima` | `~/.colima/<profile>/docker.sock` | `colima`, `colima-<profile>` |
| Rancher Desktop | `Rancher Desktop.app` | `~/.rd/docker.sock` | `rancher-desktop` |

A context whose socket is below the folder of a tool also belongs to that tool. Other
contexts (for example `ssh://`) show in a group "Other Docker contexts". When no context
exists for a socket that Gantry found, Gantry makes a candidate from the socket. The
`/var/run/docker.sock` link is resolved and counts for the tool it points to.

`DetectedTool`: `product`, `evidence: [Evidence]` (`.app(path)`, `.socket(path)`,
`.context(name)`), `isRunning` (a socket file is there), `candidates: [HostCandidate]`.

### Host plan (`MigrationHostPlan.swift`)

`HostCandidate`: `name`, `endpoint` (`.socket(path)`, `.ssh(SSHEndpoint)`,
`.unsupported(text)`), `product`. `MigrationHostPlan.state(of:existing:defaultLocalSocket:)`
gives `.new`, `.alreadyAdded(hostName)` or `.unsupported(reason)`. Socket paths compare after
`~` expansion and symbolic-link resolution. The default Local host (no socket override)
counts as the socket that `DockerSocketDiscovery.discover()` finds. SSH compares user (empty
= same), host (case-insensitive) and port. `host(for:)` makes the `DockerHost`: `.local` with
`socketPathOverride` for a socket, `.ssh` for SSH, the name of the tool or context.

### Copy (`MigrationCopyPlan.swift`, `HostSession+Migration.swift`)

- `MigrationCopyPlan.images(source:target:)`: tagged images of the source (one row for each
  tag, `<none>` dropped), `isOnTarget` when `ImageReference.parse(...).canonical` matches a
  target tag. The default selection is the rows that are not on the target.
- `MigrationCopyPlan.volumes(source:target:)`: volume names, `isOnTarget` when the name is
  taken. The default selection is empty (volumes can be large).
- `HostSession.copyImage(_:to:progress:)`: needs a Docker source and an Apple target. It
  reads `client.saveImages(references: [ref])` as a `ByteStreamArchiveReader` and writes into
  `AppleImageLoadWriter` (both in `HostSession+Migration.swift`) (`StreamingProcess` of `container image load` with stdin). Then it
  refreshes the target images. `ArchivePump` of spec 022 moves the chunks.
- Volumes: `HostSession.copyVolume(name, to: target, as: name, progress:)` (spec 022).
- `MigrationActions` (App) starts one `LongOperationRunner.run(.storage, …)` for each item,
  one after the other, so Activity shows each item and its bytes.

### Compose summary (`MigrationComposeSummary.swift`)

Groups the source containers by `com.docker.compose.project`. For each project: services
(sorted, unique), `working_dir`, `config_files` (split at commas). `isLocalFile` is true only
for a local socket source and a file that exists.

### App

- `App/Views/Migration/MigrationAssistantSheet.swift`: step header, Back and Next buttons, three step
  views in small files (`MigrationHostsStep`, `MigrationCopyStep`, `MigrationComposeStep`).
- `App/Views/Migration/MigrationWelcomeCard.swift`: on the dashboard, when detection finds a
  tool and the card is not dismissed. The dashboard runs the detection, because a `.task` on
  an empty view does not run.
- File menu: `CommandGroup(after: .importExport)` "Move from Docker Desktop or OrbStack…".
- Link `gantry://migrate?step=hosts|copy|compose` opens the sheet at a step (for `gantry-ctl`
  checks). ContentView uses `.sheet(item:)` with the step. `debug/snapshot` also writes an open
  sheet to `<name>-sheet.png`. Debug link
  `gantry://debug/migrate?images=…&volumes=…&host=…&target=…` starts the copies without the
  sheet.

## Research decisions

- **Image stream, not a file.** `docker save` output of Docker 29 is an OCI layout with
  `index.json`. Live check 2026-12-02: `ssh nettop.local docker save <ref> | container image
  load` loaded the image on CLI 1.7.1 (no `--input` means stdin). Alternative: save to a file
  and load it. Rejected: it needs free space on the small internal disk.
- **One image per stream.** Each image is one operation, so one failure does not stop the
  others, and Activity shows each one.
- **Architecture.** `docker save` exports only the platform of the source. An `amd64` image
  runs on Apple silicon under Rosetta. The copy step shows the source architecture when it is not
  `arm64`.
- **Not running = socket file missing.** Gantry does not start a tool. A stale socket file
  can exist. Then the host shows its normal connection error.
- **No welcome window.** Gantry starts on the dashboard, so the welcome entry is a card there.

## Constitution Check

- I (HIG): a standard sheet with a step header, a card that the user can close, and a File menu item.
- II (logic in packages): detection, host plan, copy plan, Compose summary and the image stream
  are in AppCore with Swift Testing tests and fixture folders. Views are thin.
- III (no required dependencies): Docker is only the source. Without an Apple host, the copy
  step explains what it needs. `container image load` from stdin is in CLI 1.7.1.
- IV (data safety): the steps only read the source. A failed volume copy removes
  only the volume that it made (spec 022).
- V (strings): all new strings in both catalogs with 28 languages.

## Files

- `Packages/AppCore/Sources/AppCore/Migration/{MigrationDetector,MigrationHostPlan,MigrationCopyPlan,MigrationComposeSummary,HostSession+Migration}.swift`
- `Packages/AppCore/Sources/AppCore/AppLink.swift`, `App/AppLinks/AppLinkHandler.swift`
- `Packages/AppCore/Tests/AppCoreTests/MigrationTests.swift`
- `App/Views/Migration/*.swift`, `App/Views/Dashboard/FleetDashboardView.swift`, `App/GantryApp.swift`, `App/Views/ContentView.swift`, `App/Views/Shared/AppNotifications.swift`, `App/Views/Volumes/VolumeCopySheets.swift` (the volume copy returns its operation)
- `App/Localizable.xcstrings`, `Packages/AppCore/Sources/AppCore/Resources/Localizable.xcstrings`
- `docs/automation.md`
