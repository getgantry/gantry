<!-- STE deviation: spec-kit template headings, test names, product names and paths stay verbatim. -->
# Feature Specification: AppCore Tests Without the Wall Clock

**Feature Branch**: `test/ci-clock-waits`
**Created**: 2026-12-04
**Status**: Implemented

## Context

On 2026-12-03 the AppCore job failed on CI three times with tests that passed on the Mac:

- `DiskAccessGateTests`: `folderCheckShowsTheHintWhenTheProbeIsSlow`, `bindCheckShowsTheHintWhenTheProbeIsSlow`, `overviewSkipsTheScanWhileMacOSAsks` (runs 47095026243 on main, 47095273943 on PR #93, 47102406442 on PR #90). The gate gave `.missing("Slow")`, not `.waitingForPermission("Slow")`.
- `DiagnosticsCollectorTests.collectsHostsInOrderWithATimeLimit` (run 47120522110). The slow host was `.reachable` and had no "Time limit" section.

In each test, two real timers race: a short time limit (20 ms or 300 ms) and a fake slow call (a probe that blocks 5 s, a host that sleeps 30 s). In the CI log, many tests in the same second report "passed after 1.9 s". Probably the runner stopped the process or its threads for some time. When both timers are due at the same time, the order in which they resume is not known. The slow call can win, and the test fails. A local run with a busy CPU did not show the failure. A local run with a stopped process also did not show it, because the window of the race is only 20 ms. Thus the fix removes the race, not the delay.

Spec 015 changed fixed sleeps to waits for events. This spec removes the races between two timers.

## User Scenarios and Testing

### User Story 1 - CI gives the same result as a local run (Priority: P1)

A maintainer opens a pull request. The AppCore tests pass on a slow or loaded CI runner when they pass on the Mac.

**Why this priority**: A false failure blocks the merge of unrelated pull requests (PRs #90 and #93, and main).

**Independent Test**: Run `DiskAccessGateTests` and `DiagnosticsCollectorTests` 20 times, and 20 times more while all CPU cores are busy. All runs pass.

**Acceptance Scenarios**:

1. **Given** a runner that stops the test process for some seconds, **When** a `DiskAccessGateTests` test runs, **Then** the result does not change, because the time limit is a test clock and the slow probe blocks until the test releases it.
2. **Given** the same runner, **When** a `DiagnosticsCollectorTests` test runs, **Then** the result does not change, because the time limit is a test clock and the slow host never answers.
3. **Given** the same runner, **When** a test waits for a condition, **Then** the wait ends when the condition is true. The time limit of the wait only stops a test that fails.

## Requirements

- **FR-001**: `DiskAccessGate` and `DiagnosticsCollector.collect` MUST take a clock for their time limits. The default MUST be `ContinuousClock`, so the app behaves as before.
- **FR-002**: A test MUST NOT race a real time limit against a real delay. A test that needs the limit to expire uses a clock that expires at once and a fake call that ends only when the test releases it. A test that needs the limit not to expire uses a clock that does not move.
- **FR-003**: A test MUST NOT check the elapsed wall-clock time to prove that a call does not wait. It proves this with a fake call that is still blocked when the call returns.
- **FR-004**: A wait for a condition in the changed tests MUST have a time limit of at least 30 s and MUST end as soon as the condition is true.

## Success Criteria

- **SC-001**: The changed tests pass 20 times in a row, and 20 times in a row while all CPU cores are busy.
- **SC-002**: The AppCore job passes on CI for the pull request of this spec.
