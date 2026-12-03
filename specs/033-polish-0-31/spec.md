<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, UI strings, daemon messages and paths stay verbatim. -->
# Feature Specification: Polish Fixes for the 0.31 Features

**Feature Branch**: `fix/polish-0-31`

**Created**: 2026-12-03

**Status**: Implemented. The live checks are in tasks.md.

**Input**: User description: "Fix the findings of the GUI checks of the 0.31 features (gui-checks/REPORT.md): the container detail with the Checkpoints tab does not fit the 1160 pt window, the local domains proxy keeps an old container IP, the migrate assistant cannot be closed early, a folder on the Dock icon opens a second main window, Cmd+Delete does not remove, a memory limit on a Docker container without limits fails, and the volume Created time does not update. Then tick the GUI-checked tasks of the 0.31 specs."

## Context

On 2026-12-03 a worker clicked through each 0.31 feature in a Debug build (`/Volumes/SanDisk2Tb/builds/gantry-031/gui-checks/REPORT.md`, `results.txt`, screenshots in `gui-checks/shots/`). One check failed (031 layout). The other findings are usability defects. Each user story below is one finding and is independent of the others.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - The container detail fits the window (Priority: P1)

A user opens a container on an experimental Docker host. The detail has 9 tabs, with Checkpoints. In the default and minimum window (1160 pt) all tabs, the header and the sidebar are fully visible. Today the tab bar pushes the detail wider than the window and cuts the sidebar and the Inspect tab.

**Why this priority**: The only FAIL of the GUI checks. Constitution principle I: nothing gets truncated.

**Independent Test**: Snapshot the Checkpoints tab of a container on an experimental host at 1160 pt, in light and dark mode.

**Acceptance Scenarios**:

1. **Given** a container with 9 tabs in a 1160 pt window, **When** the detail shows, **Then** the bar shows the first tabs and a "More" menu with the last tabs, and nothing is cut.
2. **Given** the More menu, **When** the user selects Checkpoints, **Then** the Checkpoints tab shows, the menu title is "Checkpoints" and no segment is selected.
3. **Given** a wide window, **When** all tabs fit, **Then** the bar shows all tabs and no menu.

---

### User Story 2 - A local domain follows a container that runs again (Priority: P1)

A user removes the Apple container `gui-web` and runs it again with the same name. It gets a new IP. `http://gui-web.gantry.localhost/` shows the new container in a few seconds. Today the proxy keeps the old IP for more than 40 s.

**Why this priority**: The feature looks broken after a normal developer loop (remove, run).

**Independent Test**: Unit tests for the address rule and for a new connect after a failed connect. Live: remove and run `gui-web` again, then load the URL.

**Acceptance Scenarios**:

1. **Given** a route to an Apple container, **When** the container runs again with the same name, **Then** the route uses the new IP after the next list refresh.
2. **Given** a route with an IP that does not answer, **When** a request comes, **Then** the proxy inspects the container again and connects to the new IP in the same request.
3. **Given** the new upstream is the same as the old one, **When** the connect fails again, **Then** the proxy answers "Container Not Reachable" (502).

---

### User Story 3 - The migrate assistant can be closed on each step (Priority: P2)

A user opens File > "Move from Docker Desktop or OrbStack…" and wants to stop. A Cancel button is on each step, and Escape closes the sheet. The "App:" evidence row has an icon that does not look like a checkbox.

**Independent Test**: Open the sheet, press Escape on step 1 and step 2; snapshot step 1.

**Acceptance Scenarios**:

1. **Given** the assistant on any step, **When** the user presses Escape or clicks Cancel, **Then** the sheet closes and nothing changes.
2. **Given** step 1 with an app found, **When** the user looks at the rows, **Then** the "App:" row icon is a window, not a square.

---

### User Story 4 - A folder on the Dock icon opens in the open window (Priority: P2)

A user drops a folder with `.devcontainer/devcontainer.json` on the Gantry Dock icon while a main window is open. The dev container sheet opens in that window (the key window, else the front main window). Today a second main window opens.

**Independent Test**: With one main window open, send the folder with `open -a <Debug app> <folder>` (the same Apple Event as a Dock drop). Count the main windows.

**Acceptance Scenarios**:

1. **Given** one main window, **When** a folder arrives from the Dock, Finder or `open`, **Then** no new window opens and the sheet shows in that window.
2. **Given** two main windows, **When** a folder arrives, **Then** only the key (or front) window shows the sheet.

---

### User Story 5 - Command-Delete removes the selection (Priority: P3)

In a list (containers, images, volumes and others) a user presses Command-Delete. Gantry starts the same remove as Delete. A text field keeps Command-Delete for its text.

**Independent Test**: Select a test container, press Command-Delete, see the undo toast.

---

### User Story 6 - A memory limit works on a container without limits (Priority: P2)

On a Docker host, a user opens Edit Resources… for a container that was created without a memory limit and sets only Memory Limit (512m). Apply works. Today the daemon answers "Memory limit should be smaller than already set memoryswap limit, update the memoryswap at the same time".

**Independent Test**: Unit test of the update body. Live on nettop with a test container.

**Acceptance Scenarios**:

1. **Given** a container with MemorySwap 0 or -1, **When** only Memory changes, **Then** the update body has `MemorySwap: -1` (no swap limit), and the daemon accepts it without a restart.
2. **Given** a container with a swap limit, **When** only Memory changes, **Then** the body has no MemorySwap and the daemon checks it as before.

---

### User Story 7 - The volume Created time updates (Priority: P3)

The volume detail shows "Created 11 seconds ago". While the detail stays open, the text moves on: each second in the first minute, then each minute, then each hour.

**Independent Test**: Unit test of the tick rule; snapshot the detail twice, 10 s apart.

### Edge Cases

- A pane too narrow for all tabs: the bar keeps as many tabs as fit, at least 4, and puts the rest in the menu. At 1160 pt with 9 tabs the bar keeps 5.
- A menu for one tab is never made: that tab stays in the bar.
- An Apple container that stops: its address record goes away, so a later start inspects it again.
- The Docker host is over SSH or local Docker: the new connect after a failure applies only to Apple hosts (their IP changes; Docker routes go through published ports and port forwards).

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The container detail tab bar MUST fit the pane at the minimum window width (1160 pt). Tabs that do not fit MUST go to a "More" menu after the bar, in tab order.
- **FR-002**: When the selected tab is in the More menu, the menu title MUST be the tab name and no segment is selected (state not by color only). The menu MUST have the accessibility label "More Sections".
- **FR-003**: The local domains routing MUST use the cached IP of an Apple container only when that IP came from an inspect of the same container (same creation time). Else it MUST inspect again and refresh the table when the inspect ends.
- **FR-004**: When the connect to an upstream fails, the proxy MUST ask for the route again once (the controller inspects the Apple container) and connect to a different upstream if there is one; else it answers 502.
- **FR-005**: The migrate assistant MUST have a Cancel button with `.cancelAction` on each step.
- **FR-006**: The "App:" evidence row MUST use the symbol `macwindow`.
- **FR-007**: A file or folder opened from the Dock, Finder or `open` MUST show its sheet only in one main window: the target window (`AppLinkTarget.window`), or the first window when none knows its NSWindow yet. When a main window is open, the open event MUST NOT make a new window of any scene.
- **FR-008**: A list with a remove action MUST take Command-Delete as well as Delete, only while the list has focus.
- **FR-009**: The Docker resource update MUST send `MemorySwap = -1` when Memory changes, the swap field does not change, and the old MemorySwap is 0 or -1.
- **FR-010**: The volume detail MUST redraw the Created time on the schedule of `RelativeTimeTicks`.
- **FR-011**: New strings MUST have all 27 translations.

### Key Entities

- **TabOverflow**: the tabs of the bar and of the More menu (AppCore).
- **LocalDomainAddressTracker**: the creation time of each Apple container that was inspected for its IP (AppCore).
- **RelativeTimeTicks**: the next redraw time of a relative date label (AppCore).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: At 1160 pt, with 9 tabs, in light and dark mode, no control of the detail or the sidebar is cut.
- **SC-002**: After a remove and run of an Apple container with the same name, the local domain serves the new container within 10 s, or in the first request after its start.
- **SC-003**: Escape closes the migrate assistant on step 1 and step 2.
- **SC-004**: A folder sent with `open -a` while one main window is open leaves one main window.
- **SC-005**: Setting only Memory Limit on a nettop container without limits succeeds and the container does not restart.

## Assumptions

- The minimum window width stays 1160 pt (`App/GantryApp.swift`).
- The docker CLI does not set the swap in `docker update`; Gantry sets -1 because the sheet has a separate swap field and an empty one means "no change".
