<!-- STE deviation: spec-kit template headings, task format, product names, API names and paths stay verbatim. -->
# Tasks: Ask Gantry

**Input**: `/specs/029-ask-gantry/`

## AppCore

- [x] T001 [US1] `AskSnapshot` and `HostSession.askSnapshot()` in `Packages/AppCore/Sources/AppCore/Ask/`
- [x] T002 [US1] `AskPromptBuilder`: instructions, host summary grouped by Compose project, cut to a token budget
- [x] T003 [US1] `AskToolCall`, `AskDataSource` and `AskToolbox`: routing, sources, result budget, redaction, proposals
- [x] T004 [US2] `AskPlan` and `AskPlanBuilder`: name, id and project resolution, expansion of stopped/dangling/unused, duplicates, notes
- [x] T005 [US1] `AskModelSession` and `AskAssistant` with one smaller retry on a context overflow
- [x] T006 [US1] FoundationModels `Tool` wrappers (read-only), the on-device session with the guided reply `GeneratedAskAnswer`, and `AskAvailability`
- [x] T007 [US2] `AskController`: phases, confirmation queue for remove steps, run through `AskActionPerforming`
- [x] T008 [US2] `HostSession+Ask`: data source and steps through `runBulk`
- [x] T009 Unit tests in `Packages/AppCore/Tests/AppCoreTests/AskGantryTests.swift`: routing and plan with a fake session, prompt and truncation, controller

## App

- [x] T010 [US1] `AskGantryWindow` and the window group `askGantry`
- [x] T011 [US1] "Ask Gantry" row in the ⌘K palette and the palette command "Ask Gantry…"
- [x] T012 [US4] Toggle "Ask Gantry" in the Agents settings; the palette row hides when it is off
- [x] T013 Strings in the catalogs in 28 languages; `scripts/check-localization.py` shows 0 problems
- [x] T014 Debug link `debug/ask` in `AppLink` and `docs/automation.md`

## Checks

- [x] T015 `swift test` for AppCore (1020 tests)
- [x] T016 Debug build of the app with `xcodebuild`
- [x] T017 Live: `LiveAskTests` (`GANTRY_ASK_LIVE=1`) with the on-device model on this Mac (macOS 27.2, apple/container 1.7.1): list, stop plan (the container stays up until the step runs), logs source, disk-space plan without running containers, and the stop step through `performAskStep`
- [x] T018 Live UI check. Done through `debug/ask` (PNG): an answer with a logs source, and a plan with a Stop step and a Remove Containers step; nothing ran. Open: the palette row and the Run click with the shared confirmation need clicks (unit tests cover the confirmation queue), and the unavailable state was not shown live because Apple Intelligence is on and the setting key is shared with the user's app
  - GUI check 2026-12-03, gui-checks/shots/029/01-palette-row.png to 06-remove-done.png: palette row, Ask window, Run of Stop, Remove with the shared confirmation.
