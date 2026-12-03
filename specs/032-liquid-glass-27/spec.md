<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, Apple API names, product names and paths stay verbatim. -->
# Feature Specification: Liquid Glass Pass for the Xcode 27 SDK

**Feature Branch**: `feat/liquid-glass-27`

**Created**: 2026-12-03

**Status**: Implemented. The live checks T015 to T017 passed on 2026-12-03. Open: T018 needs macOS 26.0.

**Input**: User description: "The Xcode 27 / macOS 27 design pass that is still not done (research report item 14 and spec 003 hig-design-pass). With the Xcode 27 SDK, Liquid Glass cannot be turned off: check every window, sheet, toolbar, sidebar, inspector, palette, menu bar extra and widget in light and dark mode for contrast, clipped text, double backgrounds and custom backgrounds that fight glass. Use system materials and `glassEffect`/`GlassEffectContainer` only where custom chrome is needed, `.visibilityPriority` for toolbar items where the API exists, and the new sidebar behavior. Keep macOS 26 working: gate 27-only APIs with `#available`. Take before/after screenshots with gantry-ctl for each main section and attach a summary table in the PR. Keep changes in views only."

## Context

Spec 003 made the HIG pass for macOS 26. Two of its checks stayed open: T013 (VoiceOver of the charts) and T030 (light, dark, Reduce Transparency and Increase Contrast in every section). Gantry builds with the Xcode 27 SDK. Thus the system draws the sidebar, the toolbar, sheets, popovers and the menu bar extra with Liquid Glass. An app cannot turn this off.

An audit of `App/` and `Widgets/` (see plan.md) found these problems:

- Custom floating chrome uses `.regularMaterial`. This chrome is: the progress capsules of file transfers and cluster image loads, the build status badge, the terminal overlays and the drop hint. These float over content, so they are controls and must use Liquid Glass like the system controls next to them.
- Two bars draw their own `.bar` background with a `Divider`: the Add Host row under the sidebar and the storage line under the image list. On the glass sidebar and over a scroll view, this gives a double background and a hard edge. The system now uses a scroll edge effect there.
- The chart cards of the Stats tab use `.thinMaterial`. A material on content fights the glass toolbar above it and differs from the shared card style of spec 003.
- The empty state of a list puts its buttons in one row. In the narrow content column, the titles are cut ("Quick Ru…", "New Cont…" in the Containers snapshot).
- Toolbars of the list sections have four to six items. When the window is narrow, the system moves items to the overflow menu in an order that the app does not control. The SDK has `visibilityPriority` (macOS 26.1) for this.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Floating chrome looks like the system controls (Priority: P1)

A user uploads a file into a container or loads an image into a cluster. Or the user builds an image, opens a terminal or drags a Dockerfile onto the window. The floating status capsule, badge or hint uses Liquid Glass like the toolbar and the sidebar. It stays legible in light and dark mode, with Reduce Transparency and with Increase Contrast.

**Why this priority**: In these places the app draws its own chrome. Thus in these places the app can look different from the system.

**Independent Test**: Show each overlay (or check its code path) in light and dark mode and with Reduce Transparency.

**Acceptance Scenarios**:

1. **Given** a file transfer runs in Files, **When** the user looks at the progress capsule, **Then** the capsule uses `glassEffect` and the text has the same contrast as toolbar text.
2. **Given** Reduce Transparency is on, **When** an overlay shows, **Then** the glass is drawn opaque by the system and the text is legible.

---

### User Story 2 - No double backgrounds in bars (Priority: P1)

A user opens the sidebar and the Images list. The Add Host row and the storage line sit on the glass sidebar and on the scroll edge effect of the list, with no second bar fill and no hard divider line.

**Why this priority**: Double backgrounds are the most visible defect of a pre-27 layout on the 27 SDK.

**Independent Test**: Open the sidebar and Images in light and dark mode; scroll the list under the bottom bar.

**Acceptance Scenarios**:

1. **Given** the sidebar, **When** the user looks at the Add Host row, **Then** the row has no own `.bar` fill and the list scrolls under it with the system scroll edge effect.
2. **Given** the Images list, **When** the list scrolls under the storage line, **Then** the line is legible and has no own `.bar` fill.

---

### User Story 3 - Toolbar items collapse in a useful order (Priority: P2)

A user makes the main window narrow. The primary actions of a section (New Container, Quick Run, Pull Image, Create Volume, Create Network) stay in the toolbar longest. Refresh and the More menus go to the overflow menu first.

**Why this priority**: It keeps the most used action visible at small widths, but all actions stay reachable through the overflow menu today.

**Independent Test**: Open Containers and Images and make the window as narrow as possible on macOS 26.1 or later.

**Acceptance Scenarios**:

1. **Given** the window at its minimum width, **When** the toolbar has no space for all items, **Then** Refresh and More go to the overflow menu before the primary action.
2. **Given** macOS 26.0, **When** the user opens the same section, **Then** the toolbar works as before (no priority).

---

### User Story 4 - Content stays content (Priority: P3)

A user opens the Stats tab of a container. The chart cards use the same card fill as the Dashboard and the Overview, not a material.

**Independent Test**: Open the Stats tab in light and dark mode and with Increase Contrast.

**Acceptance Scenarios**:

1. **Given** Increase Contrast is on, **When** the user opens Stats, **Then** each card has the hairline border of the shared card style.

### User Story 5 - Empty state buttons are not cut (Priority: P2)

A user opens an empty list in a narrow content column. The buttons of the empty state show their full titles.

**Independent Test**: Open Containers on a host with no containers at the default window size.

**Acceptance Scenarios**:

1. **Given** the row of buttons is wider than the column, **When** the empty state shows, **Then** the buttons stack vertically with full titles.

### Edge Cases

- macOS 26.0: the toolbar keeps the 26.0 behaviour, because `visibilityPriority` starts at 26.1.
- Reduce Transparency: the system draws `glassEffect` as an opaque fill. Gantry adds no fallback.
- The in-app snapshot of `gantry-ctl` cannot draw Liquid Glass; screenshots of glass parts can look blank there.
- Bulk selection adds a toolbar menu; it is a primary action for that moment and gets a high priority.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Custom floating chrome (status capsules, badges, overlays and hints over content) MUST use `glassEffect` instead of a material.
- **FR-002**: Content (cards, charts, lists, logs, terminals) MUST NOT use Liquid Glass or a material as its background.
- **FR-003**: Bars inside the sidebar or under a scroll view MUST NOT draw their own `.bar` fill or divider; they MUST use `safeAreaBar` so the system scroll edge effect applies.
- **FR-004**: List section toolbars MUST give the primary create action a high visibility priority and Refresh and More menus a low priority, on macOS 26.1 and later.
- **FR-005**: APIs newer than macOS 26.0 MUST be behind `#available` with the 26.0 behaviour as the fallback.
- **FR-006**: The change MUST stay in the app views (`App/Views`). No logic, API or string change.
- **FR-007**: The behaviour of every action MUST stay the same.
- **FR-008**: The buttons of an empty state MUST show their full titles. When one row is too wide, they MUST stack.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: `grep` finds 0 uses of `.regularMaterial`, `.thinMaterial` or `.bar` as a background in `App/Views` after the change, except where plan.md gives a reason.
- **SC-002**: Every main section has a before and an after snapshot in light and dark mode, and the PR has a summary table.
- **SC-003**: The Debug app builds with the Xcode 27 SDK and the macOS 26.0 deployment target, and all package tests pass.

## Assumptions

- The SDK is MacOSX27.2. Its SwiftUI interface has no new sidebar API for `NavigationSplitView` in macOS 27. The "new sidebar behaviour" is the floating glass sidebar of the system, so the app only removes what fights it (custom bar fills in the sidebar).
- The menu bar extra (`.menuBarExtraStyle(.window)`) and the widget have no custom backgrounds that fight glass; the widget keeps `containerBackground(.fill.tertiary, for: .widget)`, which the system removes in the accented and clear modes.
- The automation socket cannot switch Reduce Transparency and Increase Contrast. For these modes, the system components are checked by code review. The live check stays open.
