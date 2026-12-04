# Tasks: AppCore Tests Without the Wall Clock

**Input**: `/specs/034-ci-clock-waits/`

- [x] T001 [US1] Add the `clock` parameter to `DiskAccessGate.init`; the time limits of `check` and `waitForAccess` sleep on it
- [x] T002 [US1] Add the `clock` parameter to `DiagnosticsCollector.collect`; `withTimeout` sleeps on it for the host and log limits
- [x] T003 [US1] Add `TestClocks.swift` with `ManualClock` (moved from `PendingRemovalTests.swift`), `ImmediateClock` and `waitUntil(limit:_:)`
- [x] T004 [US1] `DiskAccessGateTests`: `GatedProbe` without its own time limit, test clocks, no elapsed-time checks, no sleep before the `onDone` check
- [x] T005 [US1] `DiagnosticsCollectorTests`: split `collectsHostsInOrderWithATimeLimit` into a test of the host order (clock that does not move) and a test of the time limit (host that never answers, `ImmediateClock`)
- [x] T006 [US1] Condition waits in `KubernetesBrowserWatchTests`, `ConnectionTestTests`, `LocalDomainsControllerTests` and `ExecSessionTests` use `waitUntil` with a 30 s limit
- [x] T007 Run the changed suites 20 times, and 20 times while all CPU cores are busy (SC-001): 51 tests in 8 suites, 20/20 idle, 20/20 with 16 busy loops on 8 cores, 10/10 while the test process is stopped for 2.5 s again and again
- [x] T008 Run all AppCore tests once: 1260 tests pass, and 3 more runs pass while all CPU cores are busy
- [x] T009 Check SC-002: the AppCore job passes on CI for the pull request (PR #105, run 47329380758)
