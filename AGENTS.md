# Instructions for coding agents

Read [ARCHITECTURE.md](ARCHITECTURE.md) before changing code. The project's shape is
**everything app-specific is an adapter** (`Sources/HighlightCore/Adapters/`). Keep it that way.

## Hard rules

1. **New app support = a new adapter.** One file in `Sources/HighlightCore/Adapters/`, one line in
   `Adapters/StandardAdapters.swift`, one `AdapterExample` in
   `Tests/HighlightCoreTests/AdapterContractTests.swift`. Follow [docs/ADAPTERS.md](docs/ADAPTERS.md).
2. **No app knowledge outside `Adapters/`.** Do not write bundle IDs (`"com.…"`), name concrete
   adapter types (`TerminalAdapter.…`), or branch on `adapterID == "…"` anywhere else. If the
   pipeline needs app-specific behaviour, add a hook to `HighlightAdapter` (in `Models.swift`) with
   a neutral default and implement it in the adapter. `ArchitectureTests` enforces this.
3. **Never raise a number in `Tests/architecture-baseline.json`.** Never weaken, skip or delete a
   contract or architecture test to get green. If you remove a violation, lower the count.
4. **Refuse rather than guess.** `locate`/`locateAll` return nothing when the place is uncertain.
   Every adapter example needs a lookalike that must not be painted.
5. **Locators**: only the owning adapter decodes them. Changing one's shape means bumping
   `version` and still decoding the old shape.
6. **Tests use fakes.** Never read the user's real `~/.claude`, `~/.codex`,
   `~/Library/Messages` or `~/Library/Application Support/HighlightAnything` in tests.
7. **Bugs are fixed test-first**: a failing test, then the fix, then the test passes.

## Commands

```sh
swift format format -i -r Sources Tests     # format (CI runs lint --strict)
swift test                                  # all tests, contract, architecture lint
swift test --filter AdapterContract         # just the adapter contract
./scripts/build-app.sh                      # build and sign the app and hl
cd extension && npm test                    # Chrome extension end to end (needs build/hl)
```

On machines where `swift` resolves to the Command Line Tools, prefix it with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

## Before you finish

- `swift format lint --strict -r Sources Tests` is clean.
- `swift test` passes: report the count.
- If you added an adapter: it is registered, has a contract example with a lookalike, and the
  README's "What it does today" table mentions it.
- If you moved app knowledge into an adapter: the baseline is lowered.
- Do not drive the GUI or launch other apps unless asked; live checks under `scripts/roundtrip/`
  need a human's Accessibility permission.
