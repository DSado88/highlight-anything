# Architecture

Highlight Anything works in any Mac app because **everything specific to one app lives in an
adapter**. The rest of the code is generic: it captures a selection, asks the adapters what it
is, stores the answer, and later asks the adapters where to paint and how to go back.

Adding support for a new app should mean adding **one adapter file, one line in the registry
and one contract example**, with nothing else changed. Every rule below exists to keep that true.

## The layers

```
 ┌──────────────────────────── Shells (thin) ────────────────────────────┐
 │ Sources/HighlightAnything   menu-bar app: hotkey, overlay, library UI │
 │ Sources/hl                  CLI, MCP server, Chrome native host       │
 │ extension/                  Chrome extension (paints inside the page) │
 └──────────────────────────────────┬────────────────────────────────────┘
                                    │ only through HighlightCore's public API
 ┌──────────────────────── Sources/HighlightCore ────────────────────────┐
 │ Capture      ScreenCapture → CaptureContext (quote, context, app, …)   │
 │ Registry     AdapterRegistry: capture · resolve · reconcile · paint    │
 │ Adapters/    ◀── all app knowledge lives here ──▶                      │
 │ Anchoring    Anchor, Skeleton, Surroundings, TextAnchoring (generic)   │
 │ Store        SQLite: highlights + adapter-owned JSON locators          │
 │ Painting     WindowReader → WindowSnapshot → PaintComputer → rects     │
 └───────────────────────────────────────────────────────────────────────┘
```

## The flow

1. **Capture.** The hotkey reads the selection through Accessibility into a `CaptureContext`
   (quote, the text before and after, app, window title, document, web address, and the window's
   separate pieces of text).
2. **Claim.** `AdapterRegistry.capture` asks each adapter in order, children first. The first
   adapter whose `claim` returns a `Claim` owns the highlight. The claim holds a **precision**
   (`exact`, `message`, `document`, `app`) and a **locator**, a JSON blob that only that adapter
   reads, stored with the adapter's `id` and `version`.
3. **Edit.** `reconcile` asks the owning adapter's `combine` whether the capture grows,
   removes or sits apart from saved highlights. `isSamePlace` defines "the same place" for resizing.
4. **Return.** `resolve` turns the locator into a `ResolveAction` (open a URL, open a file, show a
   transcript, activate an app). Adapters decide; the shell performs.
5. **Paint.** `WindowReader` turns a window into a `WindowSnapshot` (plain data). The adapter's
   `locateAll` says where the highlight sits in it, or returns nothing. `PaintComputer` turns that
   into rectangles, and the overlay or the Chrome extension draws them.

## The rules

1. **App knowledge lives in `Sources/HighlightCore/Adapters/`.** Bundle identifiers, which
   adapter a highlight belongs to, per-app quirks. Code elsewhere asks the registry or an adapter
   hook and never checks which app it is looking at. If you need app-specific behaviour in the
   pipeline, add a hook to `HighlightAdapter` with a neutral default and implement it in the
   adapter.
2. **Refuse rather than guess.** `locate` returns nothing when the passage is missing or could be
   a lookalike. Painting in the wrong place is worse than not painting. Text is anchored by quote
   plus surrounding context, never by position alone.
3. **Locators are private and versioned.** Only the owning adapter decodes its locator. Change
   its shape by bumping `version` and still reading the old one, because highlights are kept for years.
4. **Adapters are pure enough to test.** They take a `CaptureContext` or `WindowSnapshot` and
   return data. Anything they read from disk (session files, the Messages database) comes through
   an injectable source, so tests use fakes and never the user's real data.
5. **Shells stay thin.** The app, the CLI and the extension call HighlightCore and contain no
   matching or anchoring logic.

## How the rules are enforced

| Check | Where | Catches |
|---|---|---|
| Adapter contract | `Tests/HighlightCoreTests/AdapterContractTests.swift` | Each adapter must: own its own captures, return to them, keep its locator through the store, paint where the passage is shown, **never paint a lookalike**, and toggle off when the same passage is selected again. Every registered adapter needs an example, or the suite fails. |
| Architecture lint | `Tests/HighlightCoreTests/ArchitectureTests.swift` | Bundle IDs, adapter type names, or branches on adapter IDs outside `Adapters/`. |
| Ratchet | `Tests/architecture-baseline.json` + `scripts/check-architecture-baseline.sh` (CI) | Old violations are counted per file. Counts may only go down, and CI rejects a pull request that raises one. |
| Format | `.swift-format`, `swift format lint --strict` (CI) | Style. Run `swift format format -i -r Sources Tests` to fix. |

## Known debt: good first contributions

The baseline (`Tests/architecture-baseline.json`) lists code that still knows about particular
apps. Each item is a contained refactor: add a hook, move the knowledge into the adapter, lower
the baseline. Each is tracked as an issue labelled
[`architecture`](https://github.com/DSado88/highlight-anything/issues?q=is%3Aissue+label%3Aarchitecture) (#1–#8).

- **"Is this a terminal?"** `ScreenCapture`, `WindowReader`, `PaintComputer`, `Models`
  (`capture` cleans terminal titles) and `hl` read `TerminalAdapter.bundleIDs` directly. Direction:
  give adapters a way to describe the apps they handle (how to read the window, how to clean its
  title), and have the registry answer `registry.traits(forApp:)`.
- **"Is an agent working?"** `Painter`, `TitleWatcher`, `RestTracker` and `WindowReader` call
  `TerminalAdapter.showsAgentWork`. Direction: an adapter hook, `isBusy(windowTitle:)`, so a new
  agent's spinner is taught in its own adapter.
- **Browser details.** `ScreenCapture` special-cases Safari and Firefox for reading the address,
  and `BrowserBridge` and `Reveal` use `BrowserAdapter` directly. Direction: the browser adapter
  (or per-browser children) owns how the address is read and how a page is compared.
- **Messages.** `WindowReader` holds the Messages bubble recipe, and the library view checks
  `MessagesAdapter.bundleID`. Direction: adapters supply their own window-reading recipe.
- **Ghostty padding.** `PaintComputer` and `Views` name Ghostty. Direction: terminal geometry
  belongs to the terminal adapter, per terminal app.
- **Pointers in the CLI.** `hl show` builds pointers through `ScreenTextAdapter` statics. That
  is acceptable for now, but a registry-level `pointer(...)` would remove it.

## Not built yet (adapter-shaped)

Outlook and Teams returning to the exact email or chat, Slack, PDFs (Preview, Acrobat), Mail
(`message://` links), Notes, Obsidian, VS Code and other editors, iTerm2 and WezTerm specifics,
site children for the browser (YouTube timestamps, GitHub lines, Google Docs). See
[docs/ADAPTERS.md](docs/ADAPTERS.md) to write one.
