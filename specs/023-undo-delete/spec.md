<!-- STE deviation: spec-kit template headings, product names, API paths and CLI flags stay verbatim. -->
# Feature Specification: Undo a Remove of a Container, Image, Volume or Network

**Feature Branch**: `feat/undo-delete`
**Created**: 2026-12-02
**Status**: Implemented

## User Scenarios and Testing

### User Story 1 - Remove and undo one item (Priority: P1)

A user selects a stopped container and presses Delete. The container goes out of the list at
once. A toast at the bottom of the window shows "Removed web-1" and an Undo button. The user
chooses Undo (or Edit > Undo, ⌘Z). The container comes back in the list. Gantry sent no
remove to the host.

**Why this priority**: A remove by mistake is the most frequent destructive error. A
confirmation dialog on each remove slows down users who remove items all day, and users
learn to click through it.

**Independent Test**: Remove a stopped container on an Apple host and on a Docker host. Undo
in 6 s. The container is still on the host (`container ls -a`, `docker ps -a`).

**Acceptance Scenarios**:

1. **Given** a stopped container, an image that no container uses, a volume that no container
   mounts, or a network that is not built in, **When** the user removes it, **Then** Gantry
   shows no dialog, hides the item and shows the toast.
2. **Given** a waiting remove, **When** the user chooses Undo in the toast or Edit > Undo,
   **Then** the item shows again and Gantry sends no remove.
3. **Given** a waiting remove, **When** 6 s go by, **Then** Gantry runs the real remove,
   the toast goes away and Edit > Undo no longer offers this remove.
4. **Given** an undone remove, **When** the user chooses Edit > Redo, **Then** the item
   hides again and a new 6 s wait starts.

### User Story 2 - Bulk remove and undo (Priority: P1)

The user selects 3 stopped containers and chooses Remove…. The toast shows
"Removed 3 containers". Undo brings all 3 back.

**Acceptance Scenarios**:

1. **Given** several selected items that can all wait, **When** the user removes them,
   **Then** they wait as one remove and one Undo brings back all of them.
2. **Given** a selection where one item cannot wait (for example a running container),
   **When** the user removes it, **Then** the shared confirmation shows for all items, as
   before.
3. **Given** a waiting bulk remove, **When** the wait ends, **Then** the items go through the
   existing bulk operation (progress in Activity, failures in the banner).

### User Story 3 - Removes that keep the confirmation (Priority: P1)

These removes keep the shared confirmation, with its Force button and Touch ID:

| Type | Confirmation stays when | Why |
|------|------------------------|-----|
| Container | it is running, paused or restarting | the remove must stop it (`--force`). The stop cannot be undone, and the constitution asks before Gantry stops a container. A running container that is hidden for 6 s still runs, which is confusing. |
| Image | a container uses it, or it has more than one tag | the remove needs Force. Force on an image that a container uses leaves the container with an untagged image. A plain remove of an image with several tags fails on Docker. |
| Volume | a container mounts it | the remove needs Force on Docker, and it takes the data of a container that is in use. |
| Network | never (built-in networks cannot be removed) | a remove of a network with containers fails on the host and the network comes back with the error. Nothing is lost. |

The Force variant of every remove stays in the confirmation only.

### User Story 4 - Quit, close and the setting (Priority: P2)

**Acceptance Scenarios**:

1. **Given** a waiting remove, **When** the user closes the main window, **Then** Gantry runs
   the remove at once.
2. **Given** a waiting remove, **When** the user quits Gantry, **Then** Gantry runs the remove
   before it quits. It waits 10 s at most. A remove that did not end in 10 s stops, and its
   item stays on the host.
3. **Given** the setting "Allow Undo after a remove" is off, **When** the user removes an
   item, **Then** the shared confirmation shows and the remove runs at once, as in 0.30.
4. **Given** Touch ID for destructive actions is on, **When** the user removes an item that
   can wait, **Then** Gantry asks for Touch ID first, then hides the item.

### Edge Cases

- The real remove fails (for example a container started from the image in the 6 s): the item
  shows again and the error shows in the banner, as for a remove today.
- The list refreshes during the wait: the item stays hidden.
- A selected item hides: the selection drops it, so the detail column does not show a hidden
  item.
- Two removes wait at the same time: each has its own timer; the toast shows the newest.
  Edit > Undo undoes the newest first.
- A remove from the command palette keeps the confirmation (out of scope; see Assumptions).

## Requirements

- **FR-001**: Gantry MUST hold an eligible remove for 6 s before it sends it to the host, on
  Docker and on Apple hosts.
- **FR-002**: During the wait, Gantry MUST hide the items from the Containers, Images,
  Volumes and Networks lists and show a toast with the name or the count and an Undo button.
- **FR-003**: Gantry MUST register each waiting remove with the window's undo manager, so
  that Edit > Undo and ⌘Z cancel it and Edit > Redo schedules it again.
- **FR-004**: Gantry MUST use the shared confirmation for the removes in the table of User
  Story 3, and for every Force remove.
- **FR-005**: Gantry MUST run the waiting removes when the main window closes and when the app
  quits, and wait for them for 10 s at most at quit.
- **FR-006**: A setting in Settings > General MUST turn the wait off. Off gives the 0.30
  behavior. The default is on.
- **FR-007**: The queue, the timing, the cancel and the run at quit MUST be in AppCore, with
  tests that use an injected clock.
- **FR-008**: The toast MUST have a text label, an accessible Undo button, and an
  accessibility announcement.

## Success Criteria

- **SC-001**: An undo in 6 s leaves the item on the host on Apple `container` 1.7.1 and on a
  Docker host.
- **SC-002**: Without an undo, the item is gone from the host 6 to 8 s after the remove.
- **SC-003**: After a quit with a waiting remove, the item is gone from the host.

## Assumptions

- The toast says "Removed" and not "Deleted": the menu item is "Remove…", and the toast must
  use the same word.
- Gantry has one main window. The queue belongs to the app, so a close of the main window
  runs all waiting removes.
- The command palette, the container detail toolbar and Compose Down keep the confirmation.
  They can move to the queue later.
- Counts in the sidebar and in the dashboard still count a hidden item for the 6 s.
