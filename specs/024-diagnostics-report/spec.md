<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, Docker API paths, CLI commands and paths stay verbatim. -->
# Feature Specification: Diagnostics Report

**Feature Branch**: `feat/diagnostics`

**Created**: 2026-12-02

**Status**: Implemented. The click checks of the sheet passed on 2026-12-03 (tasks.md T018).

**Input**: User description: "Help > Create Diagnostics Report… and the automation link `debug/diagnostics`. One zip with: app version and build, macOS version, hardware model, the host list with kinds and reachability (no credentials, no keys, no env values; host names masked unless the user ticks Include host names); for Apple hosts `container system status`, `container --version`, kernel and builder state, disk use; for Docker hosts `/version`, an `/info` summary (redacted) and SSH reachability; Gantry log lines of the last hour from the unified log; the last 20 operation results from Activity. A preview sheet shows exactly what is in the report before the save, and Copy Summary gives a short text for a GitHub issue. Strict redaction with AppCore tests: env vars, labels that look like secrets, tokens, IPs as an option. Report an Issue opens a prefilled GitHub new-issue URL (no upload of the file)."

## Context

When a user reports a problem, the maintainers ask for the same data each time. They ask for the Gantry version, the macOS version, the `container` version, the host kinds and the failure. Today the user collects this by hand from About, Terminal and Console. Users often paste too little, or they paste too much (host names, IP addresses, tokens in log lines).

Gantry already knows most of this data. Gantry can make the report and redact it. The user sees the redacted text before the save. Thus the maintainers get good data, and the private data of the user stays on the Mac.

## User Scenarios & Testing

### User Story 1 - Make a report and look at it before the save (Priority: P1)

The user selects Help > "Create Diagnostics Report…". A sheet opens. Gantry collects the data and shows each file of the report with its full text. The user reads it and clicks "Save…". Gantry writes one zip file to the place that the user selects.

**Independent Test**: With one Apple host and one SSH Docker host, make a report and save it. The zip holds the files that the preview showed, with the same text.

**Acceptance Scenarios**:

1. **Given** the user selects the menu item, **When** the sheet opens, **Then** it shows a progress indicator until the data is collected, and then a list of the report files.
2. **Given** the user selects a file in the list, **When** the preview shows, **Then** the text is the text that goes into the zip, byte for byte.
3. **Given** the user clicks "Save…", **When** the user selects a place, **Then** Gantry writes `Gantry-Diagnostics-<date>.zip` there, and the sheet closes.
4. **Given** a host does not answer, **When** Gantry collects the data, **Then** the report says that the host is not reachable, and the other hosts are still in the report. Each host has a time limit.

### User Story 2 - Private data stays private (Priority: P1)

The report contains no credentials, no SSH key paths, no environment values and no tokens. Host names are masked unless the user ticks "Include host names". IP addresses are masked when the user ticks "Mask IP addresses".

**Independent Test**: AppCore tests give the redactor text with env values, secret labels, tokens and IP addresses, and check the output.

**Acceptance Scenarios**:

1. **Given** text with `POSTGRES_PASSWORD=hunter2` or `"API_TOKEN": "abc"`, **When** Gantry redacts it, **Then** the value becomes `<redacted>` and the key stays.
2. **Given** a label such as `traefik.http.middlewares.auth.basicauth.users=admin:$apr1$…`, **When** Gantry redacts it, **Then** the value becomes `<redacted>`.
3. **Given** a GitHub token (`ghp_…`, `github_pat_…`), an `sk-…` key, a Slack token, an AWS access key, a JWT, a `Bearer` header, a private key block or a URL with `user:password@`, **When** Gantry redacts it, **Then** the secret part becomes `<redacted>`.
4. **Given** the host `prod-db.example.com` with the SSH user `deploy`, **When** "Include host names" is off, **Then** each place of the name and the user shows `host-2` and `<user>`. **When** it is on, **Then** the name shows, and the user is still masked.
5. **Given** "Mask IP addresses" is on, **When** the text holds `192.168.1.20` or `fe80::1`, **Then** it shows `<ip>`. Loopback addresses (`127.0.0.1`, `::1`) stay.
6. **Given** a path in the user's home folder, **When** Gantry redacts it, **Then** `/Users/<name>` becomes `~`.
7. **Given** the user changes an option, **When** the preview shows again, **Then** the text shows the new redaction at once, without a new collection.

### User Story 3 - Text for a GitHub issue (Priority: P2)

The user clicks "Copy Summary" and pastes a short text into an issue. Or the user clicks "Report an Issue". Gantry opens the new-issue page of `getgantry/gantry` in the browser with a title field and a body that holds the summary. Gantry uploads nothing.

**Acceptance Scenarios**:

1. **Given** the report is ready, **When** the user clicks "Copy Summary", **Then** the pasteboard holds a Markdown summary of at most 40 lines: app, macOS, hardware, `container` version, one line per host, and the failed operations.
2. **Given** the user clicks "Report an Issue", **When** the browser opens, **Then** the URL is `https://github.com/getgantry/gantry/issues/new` with a `body` query item that holds the redacted summary and a note to attach the zip by hand. The URL is at most 7000 characters.

### User Story 4 - A report without clicks (Priority: P3)

A maintainer or a test script runs `scripts/gantry-ctl "debug/diagnostics?path=/abs/report.zip"` against a Debug build. Gantry collects the data with the default options and writes the zip.

**Acceptance Scenarios**:

1. **Given** a Debug build, **When** the link arrives with an absolute path, **Then** Gantry writes the zip there. Options `hostnames=1` and `ips=mask` change the redaction.
2. **Given** a Release build, **When** the link arrives, **Then** Gantry does nothing.

### Edge Cases

- No hosts: the report has the app and system files and says "No hosts".
- The `container` CLI is not installed or its services are stopped: the Apple host file says so and keeps the status that the CLI gave.
- An SSH host that asks for a password or a host key: Gantry does not ask during a report. The report shows the last session status.
- The unified log gives no entries (or the store cannot open): the log file says so.
- More than 20 finished operations: only the newest 20 go in.

## Requirements

- **FR-001**: The Help menu MUST have "Create Diagnostics Report…", which opens the report sheet on the main window.
- **FR-002**: The report MUST hold these files: `summary.md` (app version and build, macOS version, hardware model, architecture, host list with kind and reachability), one `hosts/<alias>.txt` per host, `gantry-log.txt` and `activity.txt`.
- **FR-003**: For an Apple host, the file MUST hold `container --version`, `container system status --format json`, the default kernel state, the builder state and `container system df --format json`, when the CLI gives them.
- **FR-004**: For a Docker host, the file MUST hold the `/version` fields, a summary of `/info` (counts, OS, architecture, CPUs, memory, server version, swarm state) and the system disk use. For an SSH host it MUST also hold a TCP reachability check of the SSH port.
- **FR-005**: The log file MUST hold the Gantry log entries of the last hour (all Gantry processes), with time, process ID, level and category.
- **FR-006**: The activity file MUST hold the newest 20 finished operations: kind, title, host alias, state, time, and the error text for failures.
- **FR-007**: Every text in the report MUST go through the redactor of User Story 2. The redactor MUST live in AppCore and have unit tests.
- **FR-008**: The report MUST NOT hold SSH identity file paths, passwords, registry credentials, kubeconfig data or environment values.
- **FR-009**: The sheet MUST show each file with its full text before the save, and options "Include host names" (off) and "Mask IP addresses" (off).
- **FR-010**: The sheet MUST have "Copy Summary", "Report an Issue" and "Save…". Report an Issue MUST open the browser only and MUST NOT upload a file.
- **FR-011**: Each host check MUST stop after 10 seconds; a slow host MUST NOT block the report.
- **FR-012**: Debug builds MUST support `gantry://debug/diagnostics?path=<absolute path>[&hostnames=1][&ips=mask]`.
- **FR-013**: All new strings MUST be in the String Catalogs in 28 languages.

## Key Entities

- **Diagnostics snapshot**: the raw collected data (app, system, hosts, log entries, operations), before redaction.
- **Redaction options**: include host names, mask IP addresses.
- **Diagnostics report**: the list of files (name and text) after redaction, and the summary.

## Success Criteria

- **SC-001**: A report of a Mac with one Apple host and one SSH Docker host is ready in less than 15 seconds.
- **SC-002**: The AppCore redaction tests pass for every pattern in User Story 2.
- **SC-003**: A search of a saved report for the SSH host name, the SSH user and the home folder user name finds nothing when "Include host names" is off.
- **SC-004**: `scripts/check-localization.py` shows 0 problems.

## Assumptions

- The report is a zip with stored (not compressed) entries. The files are small text files, so compression is not necessary, and Gantry needs no external tool.
- The log comes from `log show` for the Gantry subsystem, with info entries. It also holds entries of earlier app runs in the last hour. A Mac that refuses `log show` gives a report with the reason in the log file.
- The redactor is careful but not perfect. The preview is the last check, so the user sees all text before it leaves the Mac.
- The report shows image and container names in the operation titles. These are not secrets.
