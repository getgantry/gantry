<!-- STE deviation: spec-kit template headings, product names, Swift names, Docker API paths, CLI commands and paths stay verbatim. -->
# Implementation Plan: Diagnostics Report

**Branch**: `feat/diagnostics` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary <!-- slop: spec-kit template heading -->

AppCore gets a `Diagnostics` folder with four parts:

- `DiagnosticsRedactor`: pure text redaction. It masks env values, secret keys and labels, token patterns, URL credentials and private key blocks. It also masks host names, SSH users, the home folder user, and IP addresses as an option.
- `DiagnosticsSnapshot`: the raw data that Gantry collects (app, system, hosts, log entries, operations). It is plain `Sendable` values.
- `DiagnosticsReport`: makes the report files and the summary from a snapshot and the redaction options. It also makes the GitHub new-issue URL. All of this is pure, so the sheet can change an option without a new collection.
- `DiagnosticsCollector`: collects a snapshot from the `AppModel` sessions and the `OperationCenter`. The side effects are behind the `DiagnosticsProbes` protocol (`container` CLI, TCP check of the SSH port, `log show`, system facts). Each host has a 10-second limit.
- `StoredZip`: writes a zip with stored entries and CRC-32. It needs no external tool.

The app gets `DiagnosticsSheet` (file list, text preview, two options, Copy Summary, Report an Issue, Save…), a Help menu item, and the Debug link `debug/diagnostics`.

## Research

- apple/container 1.7.1: `container --version` prints `container CLI version 1.7.1 (build: release, commit: a15b460)`. `container system status --format json` prints `{"status":"unregistered"}` and exits 1 when the services are not registered. `container system df --format json` fails with an XPC error when the services are stopped. The report keeps the CLI text of each failure.
- Kernel state comes from `AppleContainerControl.defaultKernel()`. Builder state comes from `builderStatus()`.
- Docker hosts: the connected `DockerClient` gives `/version`, `/info` and `/system/df`. A disconnected host gets its last status. Gantry does not connect it for the report.
- Unified log: `OSLogStore(scope: .currentProcessIdentifier)` needs no extra rights, but in the running app it took about 90 seconds (the sample shows `OSLogCurrentProcessEnumerator init`). `/usr/bin/log show --last 60m --info --style ndjson --predicate 'subsystem == "com.andrewkomkov.Gantry"'` took about 2 seconds on this Mac. Gantry uses `log show` with a 20-second limit. The parser has a test with lines from macOS 27.2.
- Hardware model: `sysctlbyname("hw.model")`.
- Zip: Foundation has no zip writer. `ditto` is a process. A small stored-zip writer is about 80 lines and is testable. `unzip -t` in a test checks it.

## Constitution Check

- Principle I (HIG): a sheet with a file list and a monospaced preview. The Help menu holds the command.
- Principle II (logic in packages): redaction, report files, summary, issue URL, zip and the collector are in AppCore with Swift Testing tests. The probes are behind a protocol.
- Principle III (no required tools): an Apple host without the CLI or with stopped services still gives a report. Docker is optional.
- Principle IV (secrets): this feature is a redaction feature. Gantry reads no credentials and no identity files. The user sees all text before the save. Nothing is uploaded.
- Principle V (strings): all new strings in the App and AppCore catalogs, 28 languages.

## Files

- `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsRedactor.swift` (new)
- `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsSnapshot.swift` (new)
- `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsReport.swift` (new)
- `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsCollector.swift` (new, with `DiagnosticsLogParser`)
- `Packages/AppCore/Sources/AppCore/Diagnostics/LiveDiagnosticsProbes.swift` (new)
- `Packages/AppCore/Sources/AppCore/Diagnostics/StoredZip.swift` (new)
- `Packages/AppCore/Sources/AppCore/AppLink.swift` (`debugDiagnostics`)
- `Packages/AppCore/Tests/AppCoreTests/DiagnosticsTests.swift` (new)
- `App/Views/Diagnostics/DiagnosticsSheet.swift` (new)
- `App/GantryApp.swift` (Help menu), `App/Views/ContentView.swift` (sheet), `App/AppLinks/AppLinkHandler.swift` (Debug link)
- `docs/automation.md`
- `App/Localizable.xcstrings`, `Packages/AppCore/Sources/AppCore/Resources/Localizable.xcstrings`
