<!-- STE deviation: spec-kit template headings, task format, product names, Swift names, CLI flags and paths stay verbatim. -->
# Tasks: Scheduled Volume Backups

**Input**: `/specs/019-volume-backups/`

**Tests**: Swift Testing in AppCore (constitution principle II). Live checks on `nettop.local` (Docker) and on this Mac (Apple `container`) with the prefix `bak-`.

## Phase 1: Setup

- [x] T001 Set `.specify/feature.json` to `specs/019-volume-backups`; build output in `/Volumes/SanDisk2Tb/builds/gantry/volume-backups/`

## Phase 2: Model and plan (US1, US2)

- [x] T002 [US1] Add `BackupSchedule`, `BackupInterval`, `BackupResult` and `BackupAlert` in Packages/AppCore/Sources/AppCore/Backups/BackupSchedule.swift
- [x] T003 [US1] Add `BackupSchedulePlan`: latest and next time, `isDue`, file name, in Packages/AppCore/Sources/AppCore/Backups/BackupSchedulePlan.swift
- [x] T004 [US2] Add the exact name pattern match, `filesToDelete(existing:recorded:volume:keep:)` and the tar check in the same file
- [x] T005 [US1] Add `BackupScheduleStore` (JSON file, `GANTRY_BACKUPS_PATH`) in Packages/AppCore/Sources/AppCore/Backups/BackupScheduleStore.swift
- [x] T006 [US1] [US2] Unit tests for the plan and the store in Packages/AppCore/Tests/AppCoreTests/BackupScheduleTests.swift

## Phase 3: Run (US1, US2, US3)

- [x] T007 [US1] Add `BackupScheduler` (tick each 60 s and at start; partial file, check, rename; record; prune; failure callback) and the `BackupEnvironment` protocol in Packages/AppCore/Sources/AppCore/Backups/BackupScheduler.swift
- [x] T008 [US1] Add `HostSession.backUpVolume` (wait for the connection, free space, Apple helper job, Docker archive stream) in Packages/AppCore/Sources/AppCore/Backups/HostSession+Backup.swift
- [x] T009 [US3] Add `LiveBackupEnvironment` (host lookup, disk not connected, folder missing, file work) in Packages/AppCore/Sources/AppCore/Backups/LiveBackupEnvironment.swift
- [x] T010 [US1] [US2] [US3] Scheduler tests with a fake environment (due run, missed run at start, no rerun after a failure, prune only recorded files, no prune after a failure, partial file removed, alert on failure) in Packages/AppCore/Tests/AppCoreTests/BackupScheduleTests.swift

## Phase 4: App (US1, US3)

- [x] T011 [US3] Add `ContainerNotifier.presentBackupFailure(_:)` and start the scheduler in App/GantryApp.swift
- [x] T012 [US1] Add `BackupScheduleSheet` and the menu item "Back Up on a Schedule…" in App/Views/Backups/BackupScheduleSheet.swift and App/Views/Volumes/VolumeListView.swift
- [x] T013 [US3] Add the Settings tab "Backups" with last run, result and next run in App/Views/Backups/BackupSettingsView.swift
- [x] T014 Add all new strings with 28 languages; `python3 scripts/check-localization.py` shows 0 problems

## Phase 5: Checks

- [x] T023 Fix in Packages/SSHKit/Sources/SSHKit/SSHDialStdioTransport.swift: a streamed response that ends in the first chunks (a small archive) finished never; `StreamHead` records the end, and tests are in Packages/SSHKit/Tests/SSHKitTests/StreamHeadTests.swift
- [x] T024 Short failure text: `BackupSchedulePlan.shortMessage` removes the CLI progress lines

- [x] T015 Run the AppCore tests (934 passed) and the SSHKit tests without the live suites (51 passed)
- [x] T016 Build the app (Debug)
- [x] T017 SC-001: live run of a Debug build on `nettop.local` (Docker over SSH) writes the archive on this Mac
- [x] T018 SC-002: live run of a Debug build on the Apple `container` host writes the archive (folder on the internal disk; see T022 for the external disk)
- [x] T019 SC-003: keep = 2 deletes only the oldest recorded archives; other files stay
- [x] T020 Failure result: a folder on a disk that is not connected gives "The disk “bak-missing-disk” is not connected." in the stored result
- [ ] T021 Look at the failure banner and the Backups tab on the screen. Not done: on 2026-12-02 the screen of this Mac was locked during the check, so `screencapture` gave a black image. The stored result of the failed schedule was checked: "The disk “bak-missing-disk” is not connected."
  - GUI check 2026-12-03 (gui-checks/shots/019/01-schedule-sheet.png to 05-after-remove.png): the Backups tab and the failed result pass. Still open: no notification banner came for the unsigned Debug build. Check with a signed build and Gantry notifications allowed.
- [x] T022 Apple host, folder on an external disk, from the app. Cause: the helper VM mounted the backup folder, and the Virtualization framework needs a sandbox extension for that folder. macOS refuses it ("Failed to issue Fuse sandbox extension") when Gantry has no access to the disk. From Terminal it worked because Terminal has the access. Fix: on Apple hosts the helper writes the tar to stdout (`tar -cf - -C /from .`), and Gantry writes the file itself (`AppleArchiveReader`, `FileArchiveWriter`, `ArchivePump` in Packages/AppCore/Sources/AppCore/Storage/VolumeArchiveIO.swift; `StreamingProcess` in Packages/DockerKit/Sources/DockerKit/Process/StreamingProcess.swift). The VM no longer mounts a folder of this Mac. Live check on 2026-12-02: a Debug build wrote `vc-probe-<date>.tar` to `/Volumes/SanDisk2Tb/…/bak-ext` in a few seconds, and the file content matched the volume (md5).
- [x] T025 Other helper jobs that still mount a folder (Export to Archive, folder volumes): the error "sandbox extension" now shows "Gantry has no access to the disk “X”. In System Settings > Privacy & Security, allow Gantry in Files and Folders (Removable Volumes) or in Full Disk Access, then try again." (`DiskAccessExplanation` in VolumeArchiveIO.swift, used by `runHelperJob`). Tests in Packages/AppCore/Tests/AppCoreTests/VolumeArchiveIOTests.swift and Packages/DockerKit/Tests/DockerKitTests/StreamingProcessTests.swift
- [x] T026 When a backup on an Apple host fails while the file is written, Gantry stops the helper and also runs `container delete --force <helper>`: stopping the `container run` process does not stop its VM (found in the live check of spec 022)
