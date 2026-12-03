<!-- STE deviation: spec-kit template headings, product names, Apple API names, CLI flags and paths stay verbatim. -->
# Implementation Plan: Polish Fixes for the 0.31 Features

**Branch**: `fix/polish-0-31` | **Date**: 2026-12-03 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/033-polish-0-31/spec.md`

## Summary <!-- slop: spec-kit template heading -->

Seven small fixes in one pull request. Each fix has its own commit.

1. Tab bar (US1): new view `App/Views/Containers/ContainerDetailTabBar.swift`. A `ViewThatFits` tries all tabs, then all but the last two, then one tab less each time, down to 4 tabs. The tabs that do not fit go to a bordered `Menu` after the segmented `Picker`. The split rule is `TabOverflow` in AppCore with tests. The menu title is the selected tab, else "More".
2. Local domains (US2): the root cause is that the Apple container ID is its name. The controller kept a set of inspected keys and used the cached inspect IP forever, so a container that ran again with the same name kept the old IP until Cmd+R cleared the details cache. New `LocalDomainAddressTracker` (AppCore) keeps the creation time of each inspected container. A new creation time drops the cached IP and inspects again, and the table refreshes when the inspect ends. `LocalDomainProxy` gets an optional `Reresolve` callback. After a failed connect it asks once for a new upstream. The controller inspects the Apple container, marks it inspected and returns the new route.
3. Migrate assistant (US3): `App/Views/Migration/MigrationAssistantSheet.swift` footer gets `Button("Cancel", role: .cancel)` with `.keyboardShortcut(.cancelAction)`. `MigrationHostsStep.swift` uses `macwindow` for the app evidence.
4. Dock drop (US4): the live check showed that SwiftUI opens a new window of the first `WindowGroup` for each open event. Three changes stop it. The main `ContentView` has `.handlesExternalEvents(preferring: ["*"], allowing: ["*"])`. Each `WindowGroup` has `.handlesExternalEvents(matching: [])`, because with only the first rule SwiftUI made a hidden window of the next scene. In `App/Views/ContentView.swift` the open receivers act only in the target window (`AppLinkTarget.window`), and they take the URL from the pending buffer. Only one window gets the buffered URL, so a cold launch that restores two windows shows one sheet.
5. Command-Delete (US5): a list does not get Command-Delete as a key press, so `onKeyPress` does not work. `DeleteCommand` in `App/Views/Shared/DestructiveConfirmation.swift` sets the focused value `removeSelection`. `RemoveSelectionCommands` adds Edit > Remove with `.keyboardShortcut(.delete, modifiers: .command)`, which calls it. The item is off when no list with a remove action has focus, so text fields keep Command-Delete.
6. Memory swap (US6): `ContainerResourceForm.dockerUpdate()` in AppCore sends `MemorySwap = -1` when Memory changes, the swap field does not, and the old swap is 0 or -1. moby `UpdateContainer` refuses `Memory > stored MemorySwap` when no swap comes with it, and 0 and -1 are below any limit.
7. Volume Created (US7): `RelativeTimeTicks` in AppCore gives the next redraw time. `RelativeTimeSchedule` (App, a `TimelineSchedule`) drives a `TimelineView` around the volume `FactGrid`.

Then the GUI-checked tasks of the 0.31 specs are ticked with a note that names the screenshots.

## Technical Context

**Language/Version**: Swift 6, Xcode 27 SDK

**Primary Dependencies**: SwiftUI, AppKit, SwiftNIO (proxy), AppCore, DockerKit

**Testing**: Swift Testing in AppCore: `TabOverflowTests`, `LocalDomainAddressTrackerTests`, `LocalDomainProxyTests` (two new tests), `ContainerResourcesTests` (two new tests), `RelativeTimeTicksTests`. Live checks with a Debug build, `scripts/gantry-ctl` and clicks with `orca computer`.

**Target Platform**: macOS 26 or later

**Project Type**: Desktop app (SwiftUI) with local Swift packages

**Constraints**: Builds go to `/Volumes/SanDisk2Tb/builds/gantry-031/polish/`. Docker live checks on `nettop.local`.

## Constitution Check

- I. HIG: the tab bar keeps the system segmented control and a standard menu. No text gets truncated at the minimum width. Pass.
- II. Logic in packages: the tab split, the address rule, the swap rule and the tick rule are in AppCore with tests. The views only use them. Pass.
- III. No required dependencies: no change. The new connect after a failure applies to Apple hosts only. Pass.
- IV. Safety: Command-Delete runs the same remove path as Delete (undo window or the shared confirmation). Cancel in the assistant changes nothing. Pass.
- V. Strings: one new key, "More Sections", with all translations. "More" and "Cancel" exist. Pass.
- Accessibility: the More menu has a label, and the selected tab shows as its title, not by color only. Pass.

## Project Structure

```text
App/Views/Containers/ContainerDetailView.swift
App/Views/Containers/ContainerDetailTabBar.swift        (new)
App/Views/ContentView.swift
App/GantryApp.swift
App/Views/Migration/MigrationAssistantSheet.swift
App/Views/Migration/MigrationHostsStep.swift
App/Views/Shared/DestructiveConfirmation.swift
App/Views/Shared/RelativeTimeSchedule.swift             (new)
App/Views/Volumes/VolumeListView.swift
App/Localizable.xcstrings
Packages/AppCore/Sources/AppCore/TabOverflow.swift      (new)
Packages/AppCore/Sources/AppCore/RelativeTimeTicks.swift (new)
Packages/AppCore/Sources/AppCore/ContainerResourceForm.swift
Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainAddressTracker.swift (new)
Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainsController.swift
Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainProxy.swift
Packages/AppCore/Tests/AppCoreTests/*                   (new and changed tests)
specs/018, 021 to 032 tasks.md                          (GUI check ticks)
```

## Complexity Tracking

No violations.
