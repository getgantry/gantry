<!-- STE deviation: spec-kit template headings, task format, product names, CLI flags and paths stay verbatim. -->
# Feature Specification: CodeQL Ignores SwiftPM Dependency Checkouts

**Feature Branch**: `ci/codeql-ignore-build`
**Created**: 2026-12-04
**Status**: Implemented, in review

## User Scenarios and Testing

### User Story 1 - Code scanning shows only alerts in Gantry code (Priority: P1)

A maintainer opens the code scanning page. Each alert is in a file of this repository, not in the source of a SwiftPM dependency.

**Why this priority**: The Swift analysis on `main` raised high alerts in `Packages/AppCore/.build/checkouts/Citadel` (alerts 3 and 4) and `Packages/AppCore/.build/checkouts/swift-certificates` (alerts 11 and 12). Gantry cannot fix code in these checkouts, and the alerts hide real ones.

**Independent Test**: Run the CodeQL workflow on a pull request. The SARIF upload of the Swift analysis has no result with a path in a `.build` directory.

**Acceptance Scenarios**:

1. **Given** the autobuild resolves the dependencies into `Packages/*/.build/checkouts`, **When** the Swift analysis ends, **Then** the uploaded SARIF file has no result in `.build`.
2. **Given** a result in a file of this repository, **When** the analysis ends, **Then** the result stays in the SARIF file.

## Requirements

- **FR-001**: The CodeQL workflow MUST give a config file with `paths-ignore: '**/.build/**'`.
- **FR-002**: The workflow MUST remove each SARIF result with a location in a `.build` directory before the upload, because `paths-ignore` is not always applied to a compiled language.
- **FR-003**: The workflow MUST keep the languages, the query suite and the categories (`/language:<lang>`) that it has now.
- **FR-004**: The change MUST NOT dismiss alerts. The open alerts close when the analysis on `main` does not report them again.

## Success Criteria

- **SC-001**: The CodeQL run on the pull request uploads no result in `.build`, and the step log shows the count before and after the filter.
