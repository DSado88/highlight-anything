# Contributing

The most useful contribution is an **adapter**: teaching Highlight Anything one more app. Start
with [ARCHITECTURE.md](ARCHITECTURE.md) (short), then [docs/ADAPTERS.md](docs/ADAPTERS.md).

Other good first contributions are the items under "Known debt" in ARCHITECTURE.md: each one moves
app knowledge out of the shared pipeline into an adapter, and lowers a number in
`Tests/architecture-baseline.json`.

## Setup

macOS 14+ and full Xcode (Swift 6).

```sh
swift test                          # unit tests, adapter contract, architecture lint
./scripts/build-app.sh              # builds and signs build/HighlightAnything.app and build/hl
open build/HighlightAnything.app    # grant Accessibility when asked
```

If `swift` picks up the Command Line Tools instead of Xcode, prefix it with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

Chrome extension: `cd extension && npm ci && npx playwright install chromium && npm test`
(needs `build/hl`).

## What CI checks on every pull request

- `swift format lint --strict -r Sources Tests`. To fix: `swift format format -i -r Sources Tests`.
- `swift test`, which includes:
  - **the adapter contract**: every registered adapter needs an example and must pass the shared rules;
  - **the architecture lint**: no bundle IDs, adapter type names or adapter-ID branches outside
    `Sources/HighlightCore/Adapters/`, beyond the counts in `Tests/architecture-baseline.json`.
- The baseline is never raised (`scripts/check-architecture-baseline.sh`). If you removed a
  violation, lower its count; the test tells you the number.
- The Chrome extension's end-to-end tests in headless Chrome for Testing.

## Ground rules

- **Fix bugs test-first.** Write a test that fails, fix the bug, and watch the test pass.
- **Refuse rather than guess.** An adapter that is unsure returns nothing. A highlight painted on
  the wrong words is a worse bug than one not painted.
- **Fakes, never real data.** Tests must not read anyone's real session files, Messages database
  or browser profile. Inject a source and use a temporary folder.
- **Privacy.** Highlights stay on the user's Mac. No network calls except to localhost (the
  library server and the MCP server), and no telemetry.
- **Keep the shells thin.** The menu-bar app, `hl` and the extension call HighlightCore; matching
  and anchoring logic belongs in the core.
- **Comments say why**, in plain English.

## Pull requests

One adapter or one fix per pull request. Say which app and version you tried by hand, and what
going back and scrolling did. Screenshots of the paint help.
