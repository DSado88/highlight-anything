# Highlight Anything

Select text in any Mac app, press ⌃⇧H, and it is saved as a durable highlight you can click to go back to.

Working title. Early MVP. [MIT licensed](LICENSE).

**Every app is an adapter, and adapters are the best way to contribute.** One Swift file teaches it
a new app; a shared contract test checks it. See [docs/ADAPTERS.md](docs/ADAPTERS.md),
[ARCHITECTURE.md](ARCHITECTURE.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## What it does today

| Where you highlight | Going back |
|---|---|
| Web page in Safari, Chrome, Arc, Brave, Edge, Firefox | Reopens the page scrolled to the passage, highlighted by the browser |
| Claude Code or Codex in a terminal | Shows the message with the passage marked, with its neighbours, and jumps to or resumes the session |
| Messages | Opens the conversation at that message |
| Outlook, Teams, Slack, Notes, Word, Electron apps and anything else that exposes its text | Brings the app forward (or reopens the file); the passage is painted whenever it is on screen again |
| Anything else | Brings the app forward; the saved quote and context are all there is |

Each highlight records how precisely it can be returned to: exact passage, message, document, or app only.

## The library

Click **Library** in the menu-bar list to open a window with every highlight you have made, each shown marked in its colour with a little of the text around it. Group by date or by app, filter by app, colour or "With notes" in the sidebar, and search quotes and notes together. Write a note under any highlight (hover and click the pencil, or right-click → Add Note); it saves as you type. "Go back" returns to where it was highlighted. While the library is open the app has a Dock icon.

## Agents reading your library

`hl mcp` is a Model Context Protocol server, run over stdin and stdout, so an agent can read your highlights and the notes on them. It is read-only and covers only your own highlights, not agent pointers. It has two tools: `search_highlights` (query, app, has_note, limit) and `get_highlight` (id, with the text around it). To add it to Claude Code:

```sh
claude mcp add --scope user highlights -- ~/Programs/highlight-anything/build/hl mcp
```

## Editing a highlight

The same shortcut edits what is already saved:

- Select text that **overlaps** a highlight and press ⌃⇧H: the highlight grows to cover both. A selection that bridges two highlights joins them.
- Select text **inside** a highlight (or the same text again) and press ⌃⇧H: the highlight is removed.

Every painted highlight under the mouse shows a remove button, in any app. It also shows a grip at each end wherever the app can say where its characters are (terminals, Messages, Outlook, Teams, Electron apps): drag a grip to grow or shrink the highlight. Every adapter applies the same rule: the new edges must be in the same place as before (the same message, bubble, email or page, as that adapter defines it), and the highlight keeps its colour, note and label. A highlight that has just moved with scrolling text gets its grips back once a fresh read has placed it.

The numbers that decide how much text is saved around a highlight and when a match is trusted live in one file, `Sources/HighlightCore/Tuning.swift`, which every adapter reads.

Two captures count as the same place only within one message block, one chat bubble, or one web page.

## Pointers: an agent showing you something

An agent (or any script) can put coloured marks on screen to point at text:

```sh
hl show --text "the line to look at" --app Ghostty --title "my chat" --color red   # any text on screen, chat or not
hl show --pending --title "my chat" --text "words I am about to write" --color green   # paints once they appear
hl marks                # what is up now
hl clear                # take them all down (or --label 2 for one)
```

Pointers are drawn with an outline, a numbered badge and the note, in one of six colours (yellow, blue, green, orange, red, purple). They belong to the agent: they are not listed with your highlights, your ⌃⇧H never edits them, and they remove themselves after 30 minutes unless given `--keep`. "Clear Claude's marks" in the menu removes them all. A pending pointer is placed by its words alone, so it needs at least 24 letters and digits and is painted only where those words appear once.

## Painting

Highlights are painted in every visible window that holds one, focused or not, in their colour (yellow by default; pick another in the menu, or right-click a highlight to recolour it). A few times a second the app re-reads only the windows a saved highlight could be in, ruled out first by title or folder. An app whose on-screen windows are all followed by their pixels (below) and have not changed since its last read is not read again, except every 10 seconds in case a change was missed.

Paint moves with its text. With Screen Recording allowed, the app watches the pixels of each painted window (only that window, never what covers it, up to six windows). When the strip of pixels under a highlight turns up some rows higher or lower, as when you scroll or a terminal pushes text up, the highlight moves by that much in the same frame. The app's own reading of the text still decides which text a highlight belongs to; the pixels decide where it is until the text has been still long enough for a fresh read to be trusted (terminals keep the text they hand out for up to half a second).

- **Fast flicks:** a highlight moving faster than it can follow without trailing is hidden, and comes back where its text is the moment it slows.
- **Text that leaves:** a highlight whose text scrolls out of the window is hidden, and found again if it scrolls back.
- **Selections, hover tints, cursors** over a highlight change its pixels but not its place: it stays.
- **Fixed headers and the box you type in** are never painted over: paint is trimmed to the scrolling area its text is in.
- **Moving a window** carries its paint with it.
- **A slow app** (one whose window takes over 0.8 s to read) is left alone for 15 seconds, then longer if it keeps happening; apps are read side by side, so it holds up no one else.
- **Without Screen Recording**, paint steps aside instead: it fades out while a window scrolls, and while Claude Code or Codex is working in a terminal (its title shows a spinner), and comes back once the text is still.

`hl track --app BUNDLE_ID` follows five bands of an app's front window for a few seconds and prints counts only: frames, moves, losses, and how long tracking took.

| App | How positions are found |
|---|---|
| Messages | Each bubble reports the rectangle of a text range |
| Terminals (Ghostty) | The terminal reports no positions, so they are computed from its character grid, read from its tty: the session's own, or else the one open terminal whose size fits the window |
| Browsers | The page's runs of text report their positions; the page address identifies the page |
| Everything else | The window's runs of text report their positions; the passage is identified by its words plus the words around it |

A highlight is painted only when its identity is certain: in Messages the bubble's text and a neighbouring bubble must both match, in a terminal the window must be showing the same session, on the web the address must match, and elsewhere the surrounding text must match as well as the passage.

Chromium and Electron apps only expose their text when asked, so the first read of such an app turns its accessibility support on. Turn painting off with "Paint highlights" in the menu.

## Build and run

Needs full Xcode (not only the Command Line Tools) and macOS 14 or later.

```sh
./scripts/build-app.sh          # builds and signs build/HighlightAnything.app and build/hl
open build/HighlightAnything.app
```

On first launch macOS asks for Accessibility permission, which is how the app reads selected text. The build script signs with your first code-signing identity so the permission survives rebuilds; with no identity it signs ad hoc and the permission must be granted again after each build.

Highlights live in `~/Library/Application Support/HighlightAnything/highlights.sqlite`.

## Tests

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

Layers:

- **Unit tests** run anywhere, including the **adapter contract** (`AdapterContractTests`) every adapter must pass and the **architecture lint** (`ArchitectureTests`). They include the 11 anchor vectors shared with the Reader highlight SDK this code was ported from.
- **`hl check-sessions`** renders random passages from your own Claude Code session files (or Codex's, with `--codex`) the way a terminal would and checks each maps back to its message. A refusal is acceptable; a wrong message is not.
- **`hl check-grids`** compares each terminal window's real character grid with the one worked out from the window's size, which is how windows with no known process are measured.
- **`scripts/roundtrip/`** are live checks against real apps. They need Accessibility permission for the terminal running them, so they cannot run in hosted CI.

## Adapters

Every app-specific behaviour is an adapter (`Sources/HighlightCore/Adapters`), and nothing outside
that folder knows about particular apps. An adapter:

- **claims** a capture it recognises, returning a precision and a locator (JSON only it reads);
- **resolves** a saved highlight into an action: open a URL or file, show a transcript, or activate the app;
- optionally **locates** the highlight in a window's text so it can be painted, and **combines**
  captures so the hotkey can grow or remove it.

Adapters can stack: `TerminalAdapter` hands off to the Claude Code and Codex adapters, the same
shape a browser adapter would use for a site-specific one. `GenericAdapter` is last and always
succeeds. Text is anchored by quote plus surrounding context, never by position alone, and a match
that is missing or ambiguous is refused instead of guessed.

To add an app: one file in `Adapters/`, one line in `Adapters/StandardAdapters.swift`, and one
example in `Tests/HighlightCoreTests/AdapterContractTests.swift`. The contract then checks it
claims, returns, survives the store, paints where the passage is, never paints a lookalike, and
toggles off. The architecture lint (`ArchitectureTests`) keeps app knowledge from leaking out of
adapters. Walkthrough: [docs/ADAPTERS.md](docs/ADAPTERS.md).

## Not built yet

Returning to the exact email or chat in Outlook, Teams and Slack, PDFs, Mail, editors, adapters loaded without recompiling, tags, sync and export. Most of these are adapters waiting to be written: see [ARCHITECTURE.md](ARCHITECTURE.md#not-built-yet-adapter-shaped).

## Chrome extension

Web highlights in Chrome are painted inside the page by a small extension (`extension/`), so the
page's own header and reply box stay on top of them and they move with scrolling. The overlay keeps
painting anything the extension could not place, and every other app.

```sh
./scripts/build-app.sh
./scripts/install-extension-host.sh   # lets Chrome start build/hl to talk to the extension
# then once: chrome://extensions → Developer mode → Load unpacked → choose the extension folder
cd extension && npm install && npm test   # 9 checks in an isolated, headless Chrome for Testing
```
