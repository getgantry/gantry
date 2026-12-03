<!-- STE deviation: spec-kit template headings, task format, product names, API names and paths stay verbatim. -->
# Implementation Plan: Ask Gantry

**Branch**: `feat/ask-gantry` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary

AppCore gets the folder `Ask/`:

- `AskSnapshot`: the lists of one host (containers, images, volumes, disk use) as values.
- `AskPromptBuilder`: the instructions and the prompt. The host summary groups containers by
  Compose project and cuts the rows to a token budget ("and 40 more").
- `AskToolCall` and `AskToolbox`: the tool routing without FoundationModels types. The toolbox
  runs read-only calls against an `AskDataSource`, records a source for each call, cuts each
  result to a budget, limits the number of reads, and records proposals.
- `AskPlanBuilder`: turns proposals into an `AskPlan` of exact steps. It resolves names, ids and
  Compose projects, expands "stopped containers", "dangling images" and "unused images" and
  "unused volumes", removes duplicates and keeps a note for each dropped target.
- `AskModelSession`: the model seam. `AskAssistant` runs one question: prompt, session,
  one smaller retry on a context overflow, plan.
- `AskFoundationModels` (`#if canImport(FoundationModels)`): four read-only `Tool` wrappers
  (`listContainers`, `readLogs`, `inspectContainer`, `readStorage`), the live on-device session
  and the availability check. The session uses guided generation: the reply type
  `GeneratedAskAnswer` has the answer text and an `actions` list. Each action goes to the
  toolbox as `.propose`. A `proposeAction` tool was tried first, and the on-device model
  (macOS 27.2) did not call it for "stop container X"; the structured field works.
- `AskController` (`@Observable`, `@MainActor`): the phases, the confirmation queue for
  remove steps, and the run of the plan through `AskActionPerforming`.
- `HostSession+Ask`: the snapshot, the data source and the steps through `runBulk`, so the
  progress shows in Activity.

The app gets `AskGantryWindow` (window group `askGantry`), an "Ask Gantry" row in the ⌘K
palette, the palette command "Ask Gantry…", a toggle in the Agents settings, and the debug
link `debug/ask`.

## Context Budget

The window is 8192 tokens (`SystemLanguageModel.default.contextSize` on this Mac). Reserved:
about 1300 for instructions, tool definitions and the reply schema, 700 for the answer, 2400
for tool results (6 reads at most, 400 tokens each). The host summary gets at most 2400
tokens, and the question at most 800 characters. On `exceededContextWindowSize` the
assistant asks once more with `AskLimits.reduced`: a 700-token summary, 200-token tool
results and 3 reads.

## Constitution Check

- Principle I: a plain window with a text field, the answer, a sources list and a plan list.
  `ContentUnavailableView` for the unavailable state.
- Principle II: routing, prompt, truncation, plan building and the controller are in AppCore
  with Swift Testing tests and a fake session. The views only show state.
- Principle III: no new tool. The feature hides when Apple Intelligence is not there.
- Principle IV: remove steps use `DestructiveAction`. Nothing runs before Run. Logs and
  settings go through `SecretRedactor`. The model runs on this Mac only.
- Principle V: all new strings are in the catalogs in 28 languages.

## Out of Scope

- Build cache, networks, machines, clusters and Kubernetes actions. The answer can point to
  "Reclaim Space…" for the build cache.
- Private Cloud Compute. The feature is on-device only.
