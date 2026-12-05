<!-- STE deviation: spec-kit template headings, type names and paths stay verbatim. -->
# Implementation Plan: AppCore Tests Without the Wall Clock

**Branch**: `test/ci-clock-waits` | **Date**: 2026-12-04 | **Spec**: [spec.md](spec.md)

## Summary

Use the pattern of `PendingRemovalQueue`: the type takes `some Clock<Duration>` and keeps a sleep closure. Tests give `ManualClock` (moves only when the test says so) or `ImmediateClock` (each sleep ends at once). The fake slow calls block until the test releases them, without their own time limit.

## Constitution Check

- Principle II (logic in packages with tests): the change is in AppCore and its tests. The new clock parameters have defaults, so the app code that calls them does not change. Side effects stay behind protocols.
- Principle V (strings): no user-facing string changes.

## Design

- `DiskAccessGate.init(probe:timeout:clock:)`: the timer of `check` and `waitForAccess` sleeps on the clock.
- `DiagnosticsCollector.collect(...clock:)`: `withTimeout` gets the sleep closure for the host and log time limits.
- Tests: `TestClocks.swift` holds `ManualClock` (moved from `PendingRemovalTests.swift`), the new `ImmediateClock` and `waitUntil(limit:_:)` for condition waits.
- `DiskAccessGateTests`: `GatedProbe` blocks until `release()` and reports its start. `FakeProbe` has no delay. The elapsed-time checks go.
- `DiagnosticsCollectorTests`: one test for the order of hosts with a clock that does not move, one test for the time limit with a host that never answers and `ImmediateClock`.
- Condition waits with a short count (`KubernetesBrowserWatchTests`, `ConnectionTestTests`, `LocalDomainsControllerTests`, `ExecSessionTests`) use `waitUntil` with a 30 s limit.

## Files

- `Packages/AppCore/Sources/AppCore/Storage/DiskAccessGate.swift`
- `Packages/AppCore/Sources/AppCore/Diagnostics/DiagnosticsCollector.swift`
- `Packages/AppCore/Tests/AppCoreTests/TestClocks.swift` (new)
- `Packages/AppCore/Tests/AppCoreTests/PendingRemovalTests.swift`
- `Packages/AppCore/Tests/AppCoreTests/DiskAccessGateTests.swift`
- `Packages/AppCore/Tests/AppCoreTests/DiagnosticsTests.swift`
- `Packages/AppCore/Tests/AppCoreTests/KubeNativeClientTests.swift`, `HostFormTests.swift`, `LocalDomainsControllerTests.swift`, `ExecAndHeadlessTests.swift`

## Not Changed

- `ContainerChangesTests.prepareLimitsTheFlatListOfALargeDiff` checks a 2 s performance limit (SC-003 of spec 018). It measures real work, so a test clock cannot replace it. It stays as it is.
