<!-- STE deviation: spec-kit template headings, Apple API names, Swift names, product names and paths stay verbatim. -->
# Implementation Plan: Liquid Glass Pass for the Xcode 27 SDK

**Branch**: `feat/liquid-glass-27` | **Date**: 2026-12-03 | **Spec**: [spec.md](spec.md)

## Summary

A new view file `App/Views/Shared/GlassChrome.swift` holds two small helpers:

- `View.floatingGlass(in:)` puts `glassEffect(.regular, in:)` on custom floating chrome. The overlays that used `.regularMaterial` use it now.
- `ToolbarContent.toolbarPriority(_:)` applies `visibilityPriority(.high)` or `visibilityPriority(.low)` on macOS 26.1 and later. On macOS 26.0 it returns the item without change.

The sidebar Add Host row and the Images storage line used `safeAreaInset` with a `.bar` fill and a `Divider`. Now they use `safeAreaBar`, and the system scroll edge effect replaces the fill. The Stats cards use the shared `cardBackground()` instead of `.thinMaterial`. The list sections mark the primary create action high and Refresh and More low.

## Research

- SDK: Xcode 27.2 (27B52), MacOSX27.2.sdk. Deployment target: macOS 26.0.
- `ToolbarItemVisibilityPriority` with `.automatic`, `.low` and `.high`, and `ToolbarContent.visibilityPriority(_:)`, are `@available(macOS 26.1)`. `init(lowerThan:)` and `init(higherThan:)` are macOS 27.0. Gantry needs only `.low` and `.high`, so the gate is `#available(macOS 26.1, *)`. `ToolbarContentBuilder.buildLimitedAvailability` exists, so an `if #available` inside a `@ToolbarContentBuilder` compiles.
- `glassEffect(_:in:)`, `GlassEffectContainer`, `safeAreaBar(edge:)` and `backgroundExtensionEffect()` are macOS 26.0 and need no gate.
- The SwiftUI interface of the 27.2 SDK has no new `NavigationSplitView` sidebar API for macOS. The new macOS 27 APIs are for documents, `TabView` sections (`TabSectionExpansion`, `TabRole.prominent`), drag reorder, `TabsPickerStyle` and `BorderedTextFieldStyle`. Gantry uses `NavigationSplitView`, which gets the floating glass sidebar from the system.
- `GlassEffectContainer` is for several glass shapes that sit near each other and must merge. Each overlay in Gantry has one glass shape. Thus the plan does not use it.

## Audit

| Place | Before | Finding | Change |
| --- | --- | --- | --- |
| Sidebar, Add Host row (`ContentView`) | `safeAreaInset` + `Divider` + `.bar` | Double background on the glass sidebar | `safeAreaBar`, no fill, no divider |
| Images, storage line (`ImageListView`) | `safeAreaInset` + `.bar` | Second bar fill over the list | `safeAreaBar`, no fill |
| Files and host Files, transfer capsule | `.regularMaterial` capsule | Custom chrome with a material | `floatingGlass(in: .capsule)` |
| Images, cluster load capsule | `.regularMaterial` capsule | Same | `floatingGlass(in: .capsule)` |
| Build Image sheet, status badge | `.regularMaterial` capsule | Same | `floatingGlass(in: .capsule)` |
| Terminal, connect and reconnect overlays | `.regularMaterial` rect | Same | `floatingGlass(in: .rect(cornerRadius:))` |
| Drop hint (`ContentView`) | `.regularMaterial` rect | Same | `floatingGlass(in: .rect(cornerRadius:))` |
| Stats tab cards | `.thinMaterial` | Material on content | `cardBackground()` |
| Empty states of lists (`ListEmptyStateView`) | One `HStack` of buttons | Titles cut in a narrow column ("Quick Ru…") | `ViewThatFits`: row, else column; `fixedSize` titles |
| List toolbars | 4 to 6 items, no priority | Overflow order is not controlled | `toolbarPriority(.high / .low)` |
| Command palette (sheet) | System sheet, accent selection fill | No conflict | None |
| Menu bar extra (`.window`) | System window, no own fill | No conflict | None |
| Widget | `containerBackground(.fill.tertiary)` | The system removes it in accented and clear modes | None |
| Settings, inspectors, popovers | System chrome only | No conflict | None |
| Tinted banners and badges (`.orange.opacity`, `.quaternary`) | Content fills | Content, not chrome | None |

`AppLinkHandler` draws `windowBackgroundColor` only behind off-screen snapshots of the menu bar, because an off-screen render has no window material. That stays.

## Constitution Check

- Principle I (HIG): glass is only on floating controls. Content has a card fill. Bars use the system scroll edge effect. The 26.1 API is behind `#available` with the 26.0 fallback. Button titles are not cut.
- Principle II (logic in packages): the change is in views only, as the task tells. The package tests run to show that nothing else changed.
- Principle III (tools): no CLI change.
- Principle IV (safety): no change to actions.
- Principle V (strings): no new or changed strings.

## Files

- `App/Views/Shared/GlassChrome.swift` (new)
- `App/Views/ContentView.swift`
- `App/Views/Images/ImageListView.swift`, `App/Views/Images/BuildImageSheet.swift`
- `App/Views/Containers/FilesView.swift`, `App/Views/Hosts/HostFilesView.swift`
- `App/Views/Shared/TerminalPane.swift`
- `App/Views/Containers/StatsView.swift`
- `App/Views/Shared/ListEmptyState.swift`
- `App/Views/Containers/ContainerListView.swift`, `App/Views/Volumes/VolumeListView.swift`, `App/Views/Networks/NetworkListView.swift`

## Verification

- Before: Debug build of `origin/main` (e5e2557). After: Debug build of the branch. Both with `GANTRY_HOSTS_PATH` set to a test host list.
- `gantry-ctl` snapshots of Dashboard, Overview, Containers, Images, Volumes, Networks, Files and System, in light and dark mode, into `/Volumes/SanDisk2Tb/builds/gantry-031/liquid-glass/shots/{before,after}/`.
- The in-app snapshot cannot draw Liquid Glass (docs/automation.md). A locked screen blocks `screencapture`. Then the glass parts are checked by code review only, and the live check stays open.
