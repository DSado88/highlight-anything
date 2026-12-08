# Writing an adapter

An adapter teaches Highlight Anything one app, or one kind of place inside an app (a site inside a
browser, an agent inside a terminal). Read [ARCHITECTURE.md](../ARCHITECTURE.md) first; it is short.

## 1. Decide what your adapter can promise

| Precision | Meaning | Example |
|---|---|---|
| `exact` | Back to the passage itself, shown highlighted | Web page with a text-fragment link |
| `message` | Back to the right message in a conversation | Claude Code, Codex, Messages |
| `document` | The right document, file or page, not the spot inside it | Outlook, Word, pointers |
| `app` | Only the app; the saved quote is all there is | The generic fallback |

Claim honestly: a lower precision that is always right beats a higher one that is sometimes wrong.

## 2. Write the adapter

One file in `Sources/HighlightCore/Adapters/`. A minimal one:

```swift
import Foundation

/// What this adapter needs to find the place again. Only this adapter reads it.
public struct ExampleLocator: Codable, Equatable, Sendable {
    public var documentID: String
}

/// <One paragraph: which app, how a place is identified, how the user is taken back.>
public struct ExampleAdapter: HighlightAdapter {
    public let id = "example"          // unique, stable forever; stored with every highlight
    public let version = 1             // bump when ExampleLocator changes shape; keep reading old ones

    public static let bundleIDs: Set<String> = ["com.example.App"]

    public init() {}

    /// Nil unless you are sure this capture is yours.
    public func claim(_ context: CaptureContext) -> Claim? {
        guard Self.bundleIDs.contains(context.appBundleID), let id = Self.documentID(from: context) else { return nil }
        return Claim(precision: .document, encoding: ExampleLocator(documentID: id))
    }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        guard let locator = try? JSONDecoder().decode(ExampleLocator.self, from: Data(highlight.locator.utf8)),
            let url = URL(string: "example://open/\(locator.documentID)")
        else { return .activate(bundleID: highlight.appBundleID) }
        return .openURL(url, bundleID: highlight.appBundleID)
    }

    /// Optional: paint. Return nothing unless the place is certain.
    public func locateAll(_ highlight: Highlight, in window: WindowSnapshot) -> [PaintMatch] {
        guard highlight.appBundleID == window.appBundleID else { return [] }
        return TextAnchoring.locate(highlight, in: window, needsContext: true)
    }

    /// Optional: editing. Without it, selecting the same passage again adds a duplicate.
    public func combine(_ new: Highlight, with saved: Highlight) -> Combination {
        TextAnchoring.combine(new, with: saved)
    }

    static func documentID(from context: CaptureContext) -> String? { /* … */ nil }
}
```

Everything else on `HighlightAdapter` has a sensible default. Read the protocol in
`Sources/HighlightCore/Models.swift`; each requirement is documented there. Good adapters to copy:

- `BrowserAdapter`: an address identifies the place; returns with a text-fragment link.
- `DocumentAdapter`: no address at all; places text by its words and their surroundings.
- `MessagesAdapter`: bubbles told apart by their neighbours, plus an injectable database.
- `AgentSessionAdapter`: reads another program's files through an injectable `AgentSessionSource`
  (that is how Claude Code and Codex share one adapter).

**Need something the protocol does not offer** (a way to read your app's window, a title to clean,
a busy state)? Add a hook to `HighlightAdapter` with a default that keeps today's behaviour, and
implement it in your adapter. Do not add `if bundleID == …` elsewhere: the architecture lint
rejects it.

## 3. Register it

Add one line to `Sources/HighlightCore/Adapters/StandardAdapters.swift`, before `GenericAdapter`
and before any broader adapter it should win over. If it refines another adapter (a site within
the browser), put it in that adapter's `children` instead.

## 4. Add a contract example

Open `Tests/HighlightCoreTests/AdapterContractTests.swift` and add an `AdapterExample` to
`adapterExamples()`: a capture your adapter should claim, a `WindowSnapshot` that shows it, and a
**lookalike**, the same words somewhere that is not this place. Until you do,
`everyRegisteredAdapterHasAContractExample` fails. Once you do, your adapter is checked to:

- own its own captures, with a locator and a version;
- return to a fresh highlight without `.unavailable`;
- keep its locator through a save and read from the store;
- paint exactly the passage where it is shown;
- **never paint the lookalike**;
- toggle off when the same passage is selected again (set `togglesOff: false` only for app-level adapters).

Then add focused tests of your own for your app's edge cases (repeated words, scrolled views,
renamed windows), in a new `Tests/HighlightCoreTests/<YourApp>Tests.swift`.

**Fakes only.** Tests must never read the real user's data (`~/.claude`, `~/.codex`, the Messages
database, browser profiles). Inject a source and point it at a temporary folder, as
`FakeClaudeHome` and `fakeCodexHome` do.

## 5. Check and open a pull request

```sh
swift format format -i -r Sources Tests
swift test
```

Say in the pull request which app and version you tested by hand, and what happened when you
went back to a highlight and when the passage scrolled.
