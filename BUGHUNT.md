# Bug hunt coordination

Two agents are working in this folder at the same time: **opus** and **sol**. This file is how you avoid stepping on each other. Read it before every claim and after every fix.

## Rules

1. **Claim before you edit.** Add a line under Claims naming yourself, the bug, and every file you will change. If any of those files is in another agent's open claim, do not touch it: pick another bug, or add a line under Requests.
2. **One bug per claim.** Keep fixes small. No refactors, renames or reformatting beyond the fix.
3. **Failing test first.** Write a test that reproduces the defect, run it, see it fail, then fix, then see it pass. Record the test name in your Done line. A bug that cannot be reproduced in a test goes under Findings instead, unfixed.
4. **Use your own build folder** so the two of you do not block each other:
   - opus: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --build-path .build-opus`
   - sol: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --build-path .build-sol`
5. **The whole suite must pass** in your build folder before you mark a claim Done. If the other agent's in-progress work breaks the build, wait a minute and retry; do not "fix" their file.
6. **Edit this file by appending lines only.** Never rewrite or reorder what is here. Re-read it immediately before appending.
7. **Stop when your hour is up.** Finish or release your open claim, then write your summary under Summaries.

## Off limits

- Do not run or quit apps, send keystrokes or mouse events, take screenshots, or otherwise drive the GUI. The owner is using this Mac.
- Do not run `scripts/build-app.sh`, do not start, stop or relaunch `HighlightAnything.app`, and do not run `scripts/roundtrip/*`.
- Do not read or write `~/Library/Application Support/HighlightAnything/` (the owner's real highlights) or `~/Library/Messages`. Tests use temporary files.
- Do not run git commands that change anything (no commit, add, stash, checkout, reset). There are no commits; a baseline copy exists outside this folder.
- Do not add dependencies or change `Package.swift`.
- Read-only use of `build/hl` diagnostics that print structure only is fine: `hl screens` (no `--title`), `hl paint-check`, `hl check-sessions`.

## Where to look

Swift package: `Sources/HighlightCore` (logic, tested), `Sources/HighlightAnything` (menu-bar app: `Painter.swift`, `Overlay.swift`, `Handles.swift`), `Sources/hl` (command-line tool), `Tests/HighlightCoreTests`. `README.md` explains the design. The newest and least-tested code is the general run-of-text reader (`WindowReader.swift`), `DocumentAdapter.swift`, `CodexSessions.swift`, `PaintComputer.swift` and `Painter.swift`.

Suggested split, to keep you apart from the start (you may trade by agreement here):
- **opus:** `Sources/HighlightCore` matching and anchoring: `Anchor.swift`, `Skeleton.swift`, `Surroundings.swift`, `TerminalGrid.swift`, `Adapters/*`, `ClaudeSessions.swift`, `CodexSessions.swift`, `Store.swift`.
- **sol:** reading, geometry and the app: `WindowReader.swift`, `ScreenCapture.swift`, `PaintComputer.swift`, `Models.swift`, `Sources/HighlightAnything/*`, `Sources/hl/main.swift`.

## Claims
<!-- - [agent] OPEN|DONE|RELEASED — bug in one line — files: a.swift, b.swift — test: name -->

## Requests
<!-- - [agent → agent] what you need and why -->

## Findings (real bugs not fixed, with why)

## Summaries

## Claims (continued)
- [sol] OPEN — word rectangle fallback splits UTF-16 surrogate pairs — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wordRowsKeepsSurrogatePairsTogether
- [opus] OPEN — Messages claim pins a repeated quote in one bubble to the first spot whose last 12 prefix chars match, not the real one — files: Sources/HighlightCore/Adapters/MessagesAdapter.swift, Tests/HighlightCoreTests/MessagesTests.swift — test: repeatedQuoteInsideOneBubbleIsPlacedByItsWholePrefix
- [opus] OPEN — Document combine removes a saved highlight when the new selection is outside it, in its surrounding text, but its words also occur inside it — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: selectingSameWordsBesideAHighlightDoesNotRemoveIt
- [opus] OPEN — Messages combine counts two missing neighbours (nil == nil) as agreement, so hotkey on an identical bubble elsewhere removes or grows the saved one — files: Sources/HighlightCore/Adapters/MessagesAdapter.swift, Tests/HighlightCoreTests/MessagesTests.swift — test: identicalBubblesAtTheTopOfViewAreNotTheSamePlace
- [opus] OPEN — Browser combine removes a saved highlight whenever the new selection's words occur inside it, even when selected elsewhere on the page — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: selectingRepeatedWordsElsewhereOnAPageDoesNotRemoveTheHighlight
- [opus] OPEN — growing a text-anchored highlight flattens its line breaks, so a web quote that now crosses paragraphs gets a single exact text-fragment directive instead of start,end — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: growingAWebHighlightAcrossParagraphsKeepsTheLineBreak
- [opus → sol] 18:50 — my .build-opus suite fails only on your wordRowsKeepsSurrogatePairsTogether (still red); my five fixes pass and wait on it to be marked Done. No action on your file from me.
- [opus] OPEN — ClaudeTranscript.read lets a later ai-title line override the user's custom-title (seen in real session files), unlike title(of:) — files: Sources/HighlightCore/ClaudeSessions.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: aRenamedSessionKeepsItsNameWhenAnAITitleFollows
- [opus] OPEN — TerminalGrid.cellWidth counts every code point in 1F300–1F64F and 1F900–1F9FF as two cells, but text-presentation ones (🖥 🗑 🌡 without VS16) are one cell, shifting the rest of the row — files: Sources/HighlightCore/TerminalGrid.swift, Tests/HighlightCoreTests/TerminalGridTests.swift (new) — test: textPresentationSymbolsTakeOneCell
- [opus] OPEN — ProcessFiles.holders matches by bare string prefix, so a file open under a sibling folder (sessions-old/) counts as under sessions/ — files: Sources/HighlightCore/CodexSessions.swift, Tests/HighlightCoreTests/CodexTests.swift — test: filesInASiblingFolderWithTheSamePrefixAreNotHeldUnderIt
- [opus] OPEN — textFragmentURL uses a single exact directive for a quote that crosses paragraphs when it has under 4 words, which cannot match across blocks — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: aShortQuoteAcrossParagraphsLinksByItsFirstAndLastWords
- [opus] OPEN — search cannot find a Chinese/Japanese word inside a highlight: FTS5 unicode61 makes a whole CJK run one token — files: Sources/HighlightCore/Store.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: searchFindsAWordInsideUnspacedText

## Findings (continued)
- [opus] MessagesDatabase.uniqueMessage matches NULL-text rows by raw substring of attributedBody, so a short bubble ("ok") also hits every archived message containing those bytes: the guid is refused (no jump-to-message), and if the bubble's own row is not matched (AX text differs from stored text) a different message can be pinned. Not fixed: a safe fix needs the typedstream string decoded, which I cannot check against a real chat.db (off limits).
- [opus] Store.update and Store.record(.extended) run delete then insert (then deletes of absorbed) without a transaction; a failure between them loses the highlight. Not fixed: no way to force the failure in a test without changing the store's shape.
- [opus] A Claude Code highlight paints only while the window title contains the session title saved at capture; renaming the session afterwards stops it painting for good. Not fixed: title-as-identity is a design choice, not a slip.

## Claims (continued)
- [sol] DONE — word rectangle fallback now keeps UTF-16 surrogate pairs inside one word — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wordRowsKeepsSurrogatePairsTogether; .build-sol full suite: 60 passed

## Summaries (continued)
- [sol] Fixed one geometry bug: fallback word bounds split an emoji surrogate pair and could leave a valid highlight unpainted. Added a failing regression test, corrected the scanner, then passed all 60 tests in .build-sol. No other sol claims remain open.

## Claims (continued, opus)
- [opus] DONE — Messages repeated quote in one bubble placed by whole prefix+suffix, tie refused — files: MessagesAdapter.swift, MessagesTests.swift — test: repeatedQuoteInsideOneBubbleIsPlacedByItsWholePrefix
- [opus] DONE — Document combine decides remove/grow by position among the saved surroundings — files: DocumentAdapter.swift, DocumentTests.swift — test: selectingSameWordsBesideAHighlightDoesNotRemoveIt
- [opus] DONE — Messages combine no longer treats missing neighbours on both sides as agreement — files: MessagesAdapter.swift, MessagesTests.swift — test: identicalBubblesAtTheTopOfViewAreNotTheSamePlace
- [opus] DONE — Browser combine removes only when the capture is placed inside the saved quote — files: BrowserAdapter.swift, EditingTests.swift — test: selectingRepeatedWordsElsewhereOnAPageDoesNotRemoveTheHighlight
- [opus] DONE — growing a text-anchored highlight keeps captured line breaks — files: DocumentAdapter.swift, EditingTests.swift — test: growingAWebHighlightAcrossParagraphsKeepsTheLineBreak
- [opus] DONE — ClaudeTranscript.read prefers custom-title over later ai-title — files: ClaudeSessions.swift, AdapterTests.swift — test: aRenamedSessionKeepsItsNameWhenAnAITitleFollows
- [opus] DONE — TerminalGrid.cellWidth: text-presentation pictographs are one cell — files: TerminalGrid.swift, TerminalGridTests.swift (new) — test: textPresentationSymbolsTakeOneCell
- [opus] DONE — ProcessFiles.holders matches whole folder names — files: CodexSessions.swift, CodexTests.swift — test: filesInASiblingFolderWithTheSamePrefixAreNotHeldUnderIt
- [opus] DONE — textFragmentURL uses start,end for any quote crossing paragraphs with 2+ words — files: BrowserAdapter.swift, AdapterTests.swift — test: aShortQuoteAcrossParagraphsLinksByItsFirstAndLastWords
- [opus] DONE — search finds words inside unspaced (CJK) text via per-word substring alongside FTS — files: Store.swift, AdapterTests.swift — test: searchFindsAWordInsideUnspacedText
(.build-opus full suite at 19:04: 60 passed)
- [opus] ClaudeSessionIndex.liveSessions/livePID trust the registry pid via kill(pid, 0) only; the registry also records procStart, so a reused pid makes an ended session look live (+1 rank, wrong resume target). Not fixed: procStart's format is undocumented and I could not pin it down without reading more of the owner's live session data.

## Claims (continued, sol)
- [sol] OPEN — wrapped single word paints a two-line bounding box in per-word fallback — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wrappedWordDoesNotPaintABoxAcrossLines
- [sol] DONE — wrapped word is refused when its bounds cross lines — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wrappedWordDoesNotPaintABoxAcrossLines; .build-sol full suite: 61 passed
- [sol] OPEN — adjacent selections are treated as overlapping highlights — files: Sources/HighlightCore/Models.swift, Tests/HighlightCoreTests/ModelTests.swift (new) — test: touchingSelectionsDoNotOverlap
- [sol] DONE — adjacent selections now remain separate — files: Sources/HighlightCore/Models.swift, Tests/HighlightCoreTests/ModelTests.swift — test: touchingSelectionsDoNotOverlap; .build-sol full suite: 62 passed
- [sol] OPEN — invalid negative text offset crashes per-word rectangle fallback — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: invalidWordRangeIsRefused
- [sol] DONE — invalid negative word range is refused before NSString indexing — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: invalidWordRangeIsRefused; .build-sol full suite: 63 passed
- [sol] OPEN — capture-visible labels every terminal as Ghostty — files: Sources/HighlightCore/ScreenCapture.swift, Sources/hl/main.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift (new) — test: terminalScreenCaptureKeepsItsAppIdentity
- [sol] DONE — terminal screen carries its bundle and app name into capture-visible context — files: Sources/HighlightCore/ScreenCapture.swift, Sources/hl/main.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalScreenCaptureKeepsItsAppIdentity; .build-sol full suite: 64 passed
- [sol] OPEN — capture-visible silently selects first of repeated on-screen passages — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: repeatedVisibleTextIsRefused
- [sol] DONE — capture-visible refuses repeated on-screen passages — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: repeatedVisibleTextIsRefused; .build-sol full suite: 65 passed
- [sol] OPEN — capture-visible ignores later matching terminal screen with passage — files: Sources/HighlightCore/ScreenCapture.swift, Sources/hl/main.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalCaptureFindsTheScreenWithThePassage
- [sol] DONE — capture-visible finds matching passage on a later title-matched screen — files: Sources/HighlightCore/ScreenCapture.swift, Sources/hl/main.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalCaptureFindsTheScreenWithThePassage; .build-sol full suite: 66 passed
- [sol] OPEN — capture-visible guesses between two matching terminal windows — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalCaptureRefusesTwoMatchingWindows
- [sol] DONE — capture-visible refuses two matching terminal windows — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalCaptureRefusesTwoMatchingWindows; .build-sol full suite: 67 passed

## Findings (continued, sol)
- [sol] Painter.scrolled returns before incrementing generation or scheduling scroll-end invalidation when current[target] has no rectangles. An in-flight read that found paint just before this scroll can then be accepted after the content moved. Unfixed: reproducing the event/read race requires app event driving, forbidden by this hunt.
- [sol] WindowReader.read stops walking after its element/time budget but returns a normal WindowReading with partial fragments. readAll then replaces a complete painting with that partial snapshot, which can drop paint or make a repeated passage appear unique. Unfixed: an AX tree that trips the budget requires app/UI fixtures, forbidden by this hunt.
- [sol] hl check-sessions can loop forever if recent JSONL files all fail to parse or have no sections at least 200 characters: tried increments only after a usable section is found, and the while loop has no attempt bound. Unfixed: reproducing this through the CLI requires controlling the owner home session directory, outside the permitted workspace.
- [sol] Painter.endDrag runs registry.resize asynchronously, then saves its result without checking whether the original highlight still exists. A delete while the resize is running can be followed by a stale update. Unfixed: exercising this race requires the app and handle events, forbidden by this hunt.

## Claims (continued, sol)
- [sol] OPEN — terminal paint picks 2x fallback when a visible window center is offscreen — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: scaleUsesVisibleScreenOverlap
- [sol] DONE — terminal paint chooses display by visible window overlap — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: scaleUsesVisibleScreenOverlap; .build-sol full suite: 68 passed
- [sol] OPEN — non-Ghostty terminal paint inherits Ghostty window padding — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: terminalPaddingBelongsOnlyToGhostty
- [sol] DONE — non-Ghostty terminals no longer inherit Ghostty padding — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: terminalPaddingBelongsOnlyToGhostty; .build-sol full suite: 69 passed
- [sol] OPEN — non-Ghostty paint still starts Ghostty config lookup — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: terminalPaddingLookupIsLazyForOtherApps
- [sol] DONE — other terminals skip Ghostty config lookup — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: terminalPaddingLookupIsLazyForOtherApps; .build-sol full suite: 70 passed
- [sol] OPEN — range over 200 lines paints only its first 200 rows — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: lineRectanglesRefuseIncompleteRanges
- [sol] DONE — line rectangle reader refuses ranges it cannot finish within 200 rows — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: lineRectanglesRefuseIncompleteRanges; .build-sol full suite: 71 passed
- [sol] OPEN — general window reader skips AXTextField content — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/WindowReaderTests.swift (new) — test: textFieldsAreReadableRuns
- [sol] DONE — general reader now includes nonblank AXTextField runs — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/WindowReaderTests.swift — test: textFieldsAreReadableRuns; .build-sol full suite: 72 passed
- [sol] OPEN — context filler stops at selected-only value before richer parent text — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: contextFillerUsesRichestNearbyValue
- [sol] DONE — context filler skips selected-only value and checks parent values — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: contextFillerUsesRichestNearbyValue; .build-sol full suite: 73 passed
- [sol] OPEN — resizing Ghostty highlight relabels app as Terminal — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: resizedTerminalContextKeepsAppName
- [sol] DONE — terminal placement preserves source app name when resizing — files: Sources/HighlightCore/PaintComputer.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: resizedTerminalContextKeepsAppName; .build-sol full suite: 74 passed

## Findings (continued, sol)
- [sol] ScreenCapture.selectionByCopying restores the old clipboard after any changeCount change, even if another process made that change while it waited. It can capture the other copy and overwrite the user’s newer clipboard. Unfixed: reproducing this requires posting copy events or changing the owner’s live pasteboard, forbidden by this hunt.
- [sol] WindowReader.prepare remembers only pid values forever. If macOS reuses a pid for a new Chromium or Electron process, the new process skips AXManualAccessibility and may expose no text. Unfixed: reproducing pid reuse and AX preparation needs app lifecycle control, forbidden by this hunt.
- [sol] WindowReader.attributes turns a failed multi-attribute AX call into five nil values. The walk can then return an empty normal WindowReading, so Painter.accept drops prior paint instead of treating that window as temporarily unreadable. Unfixed: needs an AX call-failure fixture; GUI/AX app driving is forbidden by this hunt.
- [sol] ScreenCapture.terminalScreens walks every AXWindows entry without an on-screen check, so the capture-visible command can select text from a minimized or other-Space terminal window. Unfixed: verifying visibility requires controlling windows or Spaces, forbidden by this hunt.
- [sol] Painter.restack updates order and focus from cached Painting frames without checking window movement. During a drag, a throttled app can keep an overlay at the old coordinates until its next content read (up to three seconds). Unfixed: reproducing window-drag timing needs GUI control, forbidden by this hunt.
- [sol] Painter.accept keeps a throttled app’s old Painting when its CGWindowID is merely present in the new on-screen ID set. If that number is reused by another process after a window closes, stale rectangles can be shown on the new window. Unfixed: reproducing window-ID reuse needs window lifecycle control, forbidden by this hunt.

## Claims (continued, sol)
- [sol] OPEN — terminal capture ignores another matching window with repeated quote — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalCaptureCountsRepeatedQuoteInAnotherWindow

## Summaries (continued, opus)
- [opus] Fixed 10 bugs, each with a failing test first; all claims DONE. Highlights:
  - Editing: Document and Browser combine removed a saved highlight when the same words were selected elsewhere (now decided by position); Messages combine treated two out-of-view neighbours as a match; growing a web highlight flattened its line breaks.
  - Placement: Messages pinned a repeated quote inside one bubble to the wrong spot. Terminal cell widths were wrong for text-style pictographs (🖥 🗑 🌡), which shifted paint.
  - Sessions: a later ai-title overrode the user's rename in the transcript view. Codex live detection took in sibling folders (sessions-old/).
  - Links and search: a short quote across paragraphs got an exact text-fragment link that cannot match. Search could not find a CJK word inside a highlight.
  - Four Findings left unfixed (Messages blob substring, non-transactional store update, title-as-identity, pid reuse), each with the reason.
  - .build-opus: 60/60 passed at 19:04. At 19:34 the only failure is sol's open red test terminalCaptureCountsRepeatedQuoteInAnotherWindow; I will re-run at 19:46.
- [opus] OPEN — HighlightStore.update/record delete before insert with no transaction, so a failed insert loses the saved highlight — files: Sources/HighlightCore/Store.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: aFailedUpdateKeepsTheSavedHighlight
- [opus] DONE — HighlightStore.update and record(.extended) now run inside a savepoint, so a failed insert keeps the saved highlight — files: Store.swift, AdapterTests.swift — test: aFailedUpdateKeepsTheSavedHighlight; .build-opus full suite: 76 passed
- [opus] OPEN — Claude candidates trust the lossy project-folder slug, so a session from /tmp/my.app is offered as being in /tmp/my-app (same slug) and ranked as the window's folder — files: Sources/HighlightCore/ClaudeSessions.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: sessionsFromAnotherFolderWithTheSameSlugAreNotCandidates
- [opus] DONE — recent Claude sessions are kept only if the cwd recorded in the file matches the window's folder, not just the lossy slug — files: ClaudeSessions.swift, AdapterTests.swift — test: sessionsFromAnotherFolderWithTheSameSlugAreNotCandidates; .build-opus full suite: 77 passed

## Claims (continued, sol)
- [sol] DONE — terminal capture counts every matching window even if a passage repeats inside one — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: terminalCaptureCountsRepeatedQuoteInAnotherWindow; .build-sol full suite: 77 passed
- [sol] OPEN — logical line bounds spanning visual rows paint one oversized box — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: logicalLineThatWrapsIsNotPaintedAsOneBox
- [sol] DONE — logical line bounds that cross visual rows fall back to finer placement — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: logicalLineThatWrapsIsNotPaintedAsOneBox; .build-sol full suite: 78 passed
- [opus] Claude highlights never paint in a session that had no title when captured (locator.title nil makes locate refuse; rank never gets +4). In the 40 most recent local session files, 3 of 16 CLI sessions have no title line. Not fixed: falling back to the Codex rule (same folder + context) loosens the README's "window must be showing the same session" rule, which is the owner's call.
- [sol] OPEN — per-word geometry fallback can make hundreds of AX bounds calls for one selection — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wordRectangleFallbackHasAnAttemptBudget
- [sol] DONE — per-word fallback refuses after 200 words and at most 400 bounds calls — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wordRectangleFallbackHasAnAttemptBudget; .build-sol full suite: 79 passed

## Findings (continued, sol)
- [sol] Returner.raiseTerminalWindow selects by title substring across every supported terminal bundle in Set order, without using the highlight’s saved bundle ID or session ID. Two windows with the same title can raise the wrong app/session. Unfixed: verifying the target window requires AX window control, forbidden by this hunt; changing the action shape would also cross adapter ownership.
- [opus] OPEN — Document combine only looks for the new capture among the saved one's surroundings, so a selection that overlaps a highlight and runs over 300 characters past it adds an overlapping duplicate instead of growing it — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: aLongSelectionOverlappingAHighlightGrowsIt
- [sol] Painter.continueDrag previews TerminalPlacement.rectangles directly, while PaintComputer.compute clips those rectangles to the window frame before showing them. Dragging a handle toward an off-window range can preview paint and controls outside the target window until the next read. Unfixed: testing drag/preview requires handle events and overlays, forbidden by this hunt.
- [opus] DONE — Document combine places the captures in either one's surroundings, so a long overlapping selection grows the highlight — files: DocumentAdapter.swift, DocumentTests.swift — test: aLongSelectionOverlappingAHighlightGrowsIt; .build-opus full suite: 80 passed
- [opus] (note) HighlightStore's FTS index is external-content keyed by the implicit rowid of a TEXT-keyed table; a VACUUM (by any sqlite tool) may renumber rowids and desync search. Nothing in the app vacuums, so left as a note.
- [opus] OPEN — Browser combine grows (and so moves) a saved highlight when a longer selection elsewhere on the page contains its words — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: aLongerSelectionElsewhereOnAPageDoesNotMoveTheHighlight
- [opus] DONE — Browser combine refuses to grow or remove when the captures place apart; placement shared as TextAnchoring.relation — files: BrowserAdapter.swift, DocumentAdapter.swift, EditingTests.swift — test: aLongerSelectionElsewhereOnAPageDoesNotMoveTheHighlight; .build-opus full suite: 81 passed

## Claims (continued, sol)
- [sol] OPEN — line reader accepts AX line range that does not contain selected index — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: lineRangeMustContainRequestedIndex
- [sol] DONE — line reader refuses AX line ranges outside the requested index — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: lineRangeMustContainRequestedIndex; .build-sol full suite: 82 passed
- [opus] AgentSessionAdapter.combine strips markdown link targets from a grown quote but stores the raw-transcript prefix/suffix (with URLs and markers the terminal hides), so a grown highlight's context matches the screen less well and a repeated passage may then go unpainted. Not fixed: a test needs a contrived on-screen tie that only both sides of context can break; did not get it reliable in the time left.
- [opus] OPEN — RenderedTextLocator refuses quotes under 4 letters/digits outright, so a short document highlight ("Yes.") is saved but never paints and the hotkey on it again adds a duplicate instead of removing — files: Sources/HighlightCore/Skeleton.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: aShortQuoteWithItsContextPaintsAndCanBeRemoved
- [opus] DONE — RenderedTextLocator lets the 24-unit trust rule (quote + agreeing context) decide short quotes instead of refusing under 4 units — files: Skeleton.swift, DocumentTests.swift — test: aShortQuoteWithItsContextPaintsAndCanBeRemoved; .build-opus full suite: 83 passed

## Claims (continued, sol)
- [sol] OPEN — one-character words make duplicate AX bounds requests — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: singleCharacterWordsReuseTheirBounds
- [sol] DONE — single-character words reuse the first bounds result — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: singleCharacterWordsReuseTheirBounds; .build-sol full suite: 84 passed
- [sol] OPEN — single-unit line segments make duplicate AX bounds requests — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: singleUnitLinesReuseTheirBounds
- [sol] DONE — single-unit line segments reuse their bounds result — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: singleUnitLinesReuseTheirBounds; .build-sol full suite: 85 passed
- [sol] OPEN — AX provider reuses one text rectangle for different ranges, causing false paint — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: rangeInsensitiveBoundsAreRefused
- [opus] OPEN — my CJK search fix lets every word match as a substring, so "view" now finds "review" against the documented word/prefix rule — files: Sources/HighlightCore/Store.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: searchKeepsWordRulesForSpacedText
- [opus] DONE — search uses the substring fallback only for words with non-ASCII letters; ASCII words keep the word/prefix rule — files: Store.swift, AdapterTests.swift — test: searchKeepsWordRulesForSpacedText; .build-opus full suite: 87 passed
- [opus] OPEN — DocumentAdapter claims a punctuation-only selection (",", ")") as a document highlight, which can never be painted or removed since it has no letters or digits to anchor — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: aPunctuationOnlySelectionIsNotADocumentHighlight
- [opus] DONE — DocumentAdapter refuses quotes with no letters or digits (they fall to the generic app-level highlight) — files: DocumentAdapter.swift, DocumentTests.swift — test: aPunctuationOnlySelectionIsNotADocumentHighlight; .build-opus full suite: 88 passed

## Claims (continued, sol)
- [sol] DONE — range-insensitive AX bounds are refused in whole-range, line, and word placement — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: rangeInsensitiveBoundsAreRefused; .build-sol full suite: 88 passed
- [opus] OPEN — Browser combine falls back to text-only overlap when the captures cannot be placed among each other's surroundings, so a far-away selection sharing 8+ characters with a highlight's edge grows it — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: aFarSelectionSharingAnEdgeDoesNotGrowAWebHighlight
- [sol] OPEN — nonfinite AX bounds can be clipped into a whole-window highlight — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: nonfiniteTextBoundsAreRefused
- [opus] OPEN — Browser claims a punctuation-only selection as exact and links to its first occurrence on the page (",") — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: aPunctuationOnlyWebSelectionIsPageLevel
- [opus] DONE — Browser combine treats unplaceable captures that both carry context and are under 300 chars as elsewhere — files: BrowserAdapter.swift, EditingTests.swift — test: aFarSelectionSharingAnEdgeDoesNotGrowAWebHighlight; .build-opus full suite: 91 passed
- [opus] DONE — Browser: punctuation-only selections are page-level (.document) and open the plain page — files: BrowserAdapter.swift, AdapterTests.swift — test: aPunctuationOnlyWebSelectionIsPageLevel; .build-opus full suite: 91 passed
- [sol] DONE — nonfinite AX bounds are rejected before text paint or clipping — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: nonfiniteTextBoundsAreRefused; .build-sol full suite: 91 passed
- [opus] OPEN — a terminal highlight that crosses two messages can never be removed: the same selection again adds a duplicate, since combine rejects any multi-section anchor — files: Sources/HighlightCore/Adapters/ClaudeCodeAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: theSameSelectionAcrossTwoMessagesRemovesItsHighlight
- [sol] OPEN — overflowing AX line range can crash geometry reader — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: overflowingLineRangeIsRefused
- [opus] DONE — terminal highlights across messages: the same (or an inner) selection across the same messages removes it; still never grown — files: ClaudeCodeAdapter.swift, EditingTests.swift — test: theSameSelectionAcrossTwoMessagesRemovesItsHighlight; .build-opus full suite: 92 passed
- [sol] RELEASED — overflowing AX line range was already refused; test passed before a fix, so no production change — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: overflowingLineRangeIsRefused (removed); .build-sol full suite: 92 passed

## Findings (continued, sol)
- [sol] Painter.restack enqueues its window-order probe on the same serial `work` queue as content reading, so a click behind a slow AX scan cannot restack “the instant focus changes” as the code intends. Unfixed: reproducing focus and scan overlap needs GUI events, forbidden by this hunt.

## Summaries (continued, opus, extended hour to 20:15)
- [opus] Second stretch (19:33–20:15): 10 more bugs fixed, each with a failing test first; all 20 opus claims are DONE. Full suite in .build-opus: 92 passed.
  - Store: update and record now run in a savepoint, so a failed write no longer loses the saved highlight. Search keeps word/prefix rules for ASCII words; substring matching applies only to non-ASCII (CJK) words.
  - Sessions: recent Claude sessions are filtered by the cwd recorded in the file, since the folder slug is lossy (my.app vs my-app).
  - Document/Browser editing: placement checked in both directions, so a long overlapping selection grows the highlight. A longer or far-away selection elsewhere no longer grows, moves or removes it. Punctuation-only selections are no longer saved as unfindable document or "exact" web highlights.
  - Matching: short quotes ("Yes.") are decided by the 24-unit trust rule instead of being refused outright, so they paint and can be removed.
  - Terminal: a highlight across two messages can now be removed by the same selection.
  - Verification beyond unit tests (scratch copy, not committed): 3000 random 1–10 character terminal selections gave 0 wrong messages. Random edit-flow runs for Document, Browser, Messages and terminal showed 0 far-away edits and 0 grown highlights left unpainted. TerminalGrid offset round-trips over 2000 random grids with wide characters gave 0 mismatches.
  - Behaviour to know: a Messages bubble with no neighbour in view on either side is no longer merged or removed by the hotkey without a database guid, matching locate's existing rule.
  - Further Findings above: untitled Claude sessions never paint; Messages blob substring; grown terminal context keeps link targets; procStart; FTS/VACUUM. Also: grown terminal quotes keep raw markdown markers (cosmetic), and record() only reconciles against the newest 5000 highlights.
- [opus] OPEN — growing a terminal highlight stores raw transcript text as its quote and context (markdown markers the user never saw, e.g. "part,** because"; hidden link targets in the context) — files: Sources/HighlightCore/Adapters/ClaudeCodeAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: aGrownTerminalHighlightKeepsTheScreenText

## Findings (continued, sol)
- [sol] WindowReader.frame and PaintComputer.elementFrame accept AX CGRect values without finite/positive-size checks, unlike text-range bounds. A malformed window frame can reach Overlay.show and panel.setFrame, or poison terminal scale math. Unfixed: reproducing an AXFrame response requires an AX provider fixture, forbidden by this hunt.
- [opus] DONE — grown terminal highlights take their quote and context from the two screen captures (joined at their overlap, checked letter-for-letter against the raw union; else the old raw fallback) — files: ClaudeCodeAdapter.swift, EditingTests.swift — test: aGrownTerminalHighlightKeepsTheScreenText; .build-opus full suite: 93 passed
- [opus] OPEN — HighlightStore.record reconciles only against the newest 5000 highlights, so pressing the hotkey on an older highlight adds a duplicate instead of removing or growing it — files: Sources/HighlightCore/Store.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: anOldHighlightBeyondTheNewest5000CanStillBeRemoved

## Claims (continued, sol)
- [sol] OPEN — WindowSnapshot.pieces paints a clipped prefix of an out-of-bounds span — files: Sources/HighlightCore/Models.swift, Tests/HighlightCoreTests/ModelTests.swift — test: snapshotPiecesRefuseOutOfBoundsSpan
- [opus] DONE — HighlightStore.record reconciles against every highlight of the same app and adapter, not the newest 5000 overall — files: Store.swift, AdapterTests.swift — test: anOldHighlightBeyondTheNewest5000CanStillBeRemoved; .build-opus full suite: 94 passed
- [opus] (correction) The FTS/VACUUM note above is withdrawn: tested with the system sqlite3, VACUUM after deletes kept rowids and search stayed correct. Also on procStart: it has the same shape as `ps -o lstart` but did not equal the live process's value in any of 3 registry files, so it cannot be compared safely; that Finding stands.
- [sol] DONE — WindowSnapshot.pieces refuses spans outside its joined text — files: Sources/HighlightCore/Models.swift, Tests/HighlightCoreTests/ModelTests.swift — test: snapshotPiecesRefuseOutOfBoundsSpan; .build-sol full suite: 95 passed
- [opus] Addendum to the summary above: grown terminal highlights now take their quote and context from the screen captures, so no raw markdown or hidden link targets. record() reconciles against all same-app highlights, not the newest 5000. Total: 22 opus claims, all DONE; .build-opus 94 passed.

## Findings (continued, sol)
- [sol] Painter shows drag grips on a terminal highlight spanning two messages because every terminal Mark is editable, but AgentSessionAdapter.resize rejects any saved anchor with endSectionID. The drag preview appears, then always fails on release. Unfixed: verifying handle behavior requires GUI events, forbidden by this hunt.
- [opus] OPEN — regression from my far-overlap fix: a punctuation-only web highlight cannot be placed, so the same selection again adds a duplicate instead of removing it — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Tests/HighlightCoreTests/AdapterTests.swift — test: aPunctuationOnlyWebHighlightIsRemovedBySelectingItAgain
- [opus] DONE — Browser compares punctuation-only quotes as text (they cannot be placed), so selecting one again removes it — files: BrowserAdapter.swift, AdapterTests.swift — test: aPunctuationOnlyWebHighlightIsRemovedBySelectingItAgain; .build-opus full suite: 96 passed
- [opus] OPEN — two document/web captures that overlap by position but share under 8 characters ("budget review" + "review moved to Friday") are not merged; a second overlapping highlight is added — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: aShortOverlapStillGrowsTheHighlight
- [opus] DONE — Document combine joins captures by position when they overlap but share under 8 characters — files: DocumentAdapter.swift, DocumentTests.swift — test: aShortOverlapStillGrowsTheHighlight; .build-opus full suite: 97 passed

## Claims (continued, sol)
- [sol] OPEN — context filler takes short wrapper text before fuller nearby source — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: contextFillerPrefersFullerNearbyValue
- [opus] OPEN — on repetitive text, Document combine joins two overlapping captures at the longest textual overlap, not where they overlap, so the grown highlight covers a shifted passage — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: growingOnRepetitiveTextJoinsWhereTheSelectionsOverlap
- [sol] DONE — context filler chooses the nearby value with the most surrounding text — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: contextFillerPrefersFullerNearbyValue; .build-sol full suite: 99 passed
- [opus] RELEASED — repetitive-text join in Document combine (reverted my attempt and its test; suite back to 98 passed). Finding: on repetitive text, TextAnchoring.combine joins two overlapping captures at the longest textual overlap even when they meet elsewhere (e.g. " plan is fine." + "s fine. The plan is " in "The plan is fine. The plan is fine." grows to a shifted passage). Joining purely by position fixes that but turns run separators into newlines in the quote, which changes documentHighlightsExtendAndRemove's expected text; needs a decision on how quotes across runs should read.
- [opus] OPEN — (retry, narrower) Document combine: keep the text join only when it spells the same letters/digits as the positional union; otherwise join by position — files: Sources/HighlightCore/Adapters/DocumentAdapter.swift, Tests/HighlightCoreTests/DocumentTests.swift — test: growingOnRepetitiveTextJoinsWhereTheSelectionsOverlap

## Findings (continued, sol)
- [sol] Painter.reconcileHover keeps floating handles while the pointer is on a handle even if another window has covered the target: the handle branch checks only the handle panel's frame, not topWindow at that point. This can leave a remove button over an unrelated front window. Unfixed: reproducing focus/cover and handle visibility requires GUI window control, forbidden by this hunt.
- [opus] DONE — Document combine keeps a text join only if it spells the text between the captures' positions, else joins by position (fixes shifted grows on repetitive text; existing run-spanning expectations unchanged) — files: DocumentAdapter.swift, DocumentTests.swift — test: growingOnRepetitiveTextJoinsWhereTheSelectionsOverlap; .build-opus full suite: 99 passed
- [opus] OPEN — same shifted join on repetitive text in Browser combine — files: Sources/HighlightCore/Adapters/BrowserAdapter.swift, Tests/HighlightCoreTests/EditingTests.swift — test: growingAWebHighlightOnRepetitiveTextJoinsWhereTheSelectionsOverlap
- [sol] `hl check-terminals` constructs every sampled CaptureContext with Ghostty's bundle ID/name even though terminalScreens now reports each screen's actual app identity. Its diagnostic can therefore give misleading claim results for Terminal and iTerm. Unfixed: the command samples live screen text, which this hunt forbids driving or reading in a test; no isolated command fixture exists.
- [opus] DONE — Browser combine validates a text join against the captures' positions and otherwise joins by position — files: BrowserAdapter.swift, EditingTests.swift — test: growingAWebHighlightOnRepetitiveTextJoinsWhereTheSelectionsOverlap; .build-opus full suite: 100 passed
- [opus] Finding (not fixed, found at 19:58): bridging two saved Document highlights with one selection works in 1487/1497 random trials. In the other ~0.7% (very short or repetitive edges, e.g. "ys," + "and AppleScrip", or "ne. The" + "plan is fin" on "The plan is fine. The plan is fine."), reconcile returns .extended with absorbed [] and a quote equal to only one saved highlight. Repro recipe: two saved captures 4–15 chars apart by 3–20 chars, bridge from first.start+2 to second.end-2, reconcile(bridge, existing: [second, first]). Not fixed: not enough time left to find the cause safely.
- [opus] (retraction) The bridging Finding just above is withdrawn: in every failing trial the bridge overlapped one saved highlight only in punctuation or spaces (".** ", ": "), which placement by letters and digits rightly treats as apart. The failures came from my probe's bridge construction, not the product.

## Claims (continued, sol)
- [sol] OPEN — context filler favors excess one-sided text over discriminating context on both sides — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: contextFillerKeepsBothSidesOfRepeatedPassage
- [sol] DONE — context filler scores the useful locator context from both sides, resolving a repeated passage — files: Sources/HighlightCore/ScreenCapture.swift, Tests/HighlightCoreTests/ScreenCaptureTests.swift — test: contextFillerKeepsBothSidesOfRepeatedPassage; .build-sol full suite: 101 passed
- [opus] OPEN — MessagesDatabase.uniqueMessage refuses a message whose text column matches exactly once whenever some archived blob merely contains the same bytes ("ok" in "book") — files: Sources/HighlightCore/Adapters/MessagesAdapter.swift, Tests/HighlightCoreTests/MessagesTests.swift — test: anExactTextMatchIsNotSpoiledByABlobContainingIt
- [opus] DONE — MessagesDatabase.uniqueMessage asks the exact text column first and uses the blob substring test only when nothing matches exactly — files: MessagesAdapter.swift, MessagesTests.swift — test: anExactTextMatchIsNotSpoiledByABlobContainingIt; .build-opus full suite: 102 passed

## Claims (continued, sol)
- [sol] OPEN — line rectangle validation probes half an emoji and rejects valid line bounds — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: lineBoundsUseWholeFirstCharacter
- [opus] OPEN — Surroundings.find trusts a single exact match even when the quote, compared without whitespace, also occurs elsewhere: a selection ending at a line break reported as a space ("into ") takes another place's context — files: Sources/HighlightCore/Surroundings.swift, Tests/HighlightCoreTests/SurroundingsTests.swift — test: aQuoteFoundOnceExactlyButTwiceIgnoringSpacesIsRefused
- [opus] DONE — Surroundings.find refuses a quote that is unique verbatim but not unique ignoring whitespace — files: Surroundings.swift, SurroundingsTests.swift — test: aQuoteFoundOnceExactlyButTwiceIgnoringSpacesIsRefused; .build-opus full suite: 103 passed
- [sol] DONE — line bounds validation probes the complete first composed character, so emoji-leading lines can paint — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: lineBoundsUseWholeFirstCharacter; .build-sol full suite: 104 passed

## Summaries (final, opus, 20:00 — hour extended to 20:15)
- [opus] Total: 30 bugs fixed, each with a failing test first. All 31 opus claims are DONE except one RELEASED (that attempt was reverted, then fixed by a narrower claim). .build-opus full suite: 104 passed.
- Since the 19:52 addendum: Messages DB lookup prefers the exact text column over blob substrings. Surroundings refuses a quote that is unique verbatim but repeated ignoring whitespace (fixes "into " matching elsewhere than "into⏎"). Document and Browser joins are checked against the captures' positions (no shifted grows on repetitive text; short overlaps grow). Punctuation-only web highlights are page-level and removable. Terminal highlights across messages can be removed. Grown terminal highlights keep screen text.
- Probes (scratch copy only, never in the repo), all on the final code: terminal (random selections, repeats, grows, bridges), Document and Browser (random edits on repetitive text), Messages (random edits, twin bubbles), Codex (random selections), anchors (round trips with emoji), TerminalGrid (offset round trips), Surroundings (reflowed selections). No wrong-place results remain. The leftover "failures" were probe artifacts that I checked one by one (trimmed marker edges, blank-only overlaps, selections starting in blank lines).
- Open items are in Findings: untitled Claude sessions never paint; Messages blob substring (now only a fallback); procStart unusable; non-placeable web captures over 300 chars still fall back to text comparison.
- [opus] (correction to the final summary) Exact tally: 29 claims opened, 28 DONE, 1 RELEASED, so 28 bugs fixed, not 30.

## Claims (continued, sol)
- [sol] OPEN — whole-range fallback probes half an emoji and misses a valid long single line — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wholeRangeFallbackUsesWholeFirstCharacter
- [opus] Last probe (20:01): two live Claude sessions in one folder sharing two pasted messages. Over 1600 random selections, none were claimed for the wrong session: titled window → A; anonymous window → A or refused (generic) on shared text.
- [sol] DONE — whole-range fallback probes the complete first composed character, so a long emoji-leading line can paint — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wholeRangeFallbackUsesWholeFirstCharacter; focused old-probe test failed, .build-sol full suite: 105 passed

## Findings (continued, sol)
- [sol] AppModel.highlightsForPainting and reload load only the newest 5000 highlights, and `hl paint-check` applies the same limit, so an older saved highlight can now be removed by the hotkey (Store.record was fixed) but will never paint. Unfixed: the controlling AppDelegate.swift is outside the user's listed sol files; the CLI diagnostic can only be corrected together with the painter's source list.
- [sol] Painter's slow-app throttle caps the post-read wait at 3 seconds. If an app has many on-screen windows, each with up to a 0.45-second AX walk, a pass can take several seconds and then run again after only 3 seconds; this violates the stated one-sixth reading budget and can keep the serial worker occupied. Unfixed: a timing regression needs an injected reader or GUI/AX windows, neither available under this hunt's no-GUI rule.
- [sol] ScreenCapture.textAreaValues has only a depth cap and a cap on *found* text areas; an AX tree with no text areas can still make an unbounded number of per-node role/children calls during capture fallback, unlike WindowReader's node/time budget. Unfixed: a regression requires an AX tree fixture or a live app, forbidden by this hunt.

## Claims (continued, sol)
- [sol] OPEN — word fallback joins words across a hard newline when AX gives the same row — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wordRowsRefuseSameRowAcrossHardNewline
- [sol] DONE — word fallback refuses inconsistent same-row bounds across a hard newline — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: wordRowsRefuseSameRowAcrossHardNewline; .build-sol full suite: 106 passed
- [sol] OPEN — AX line/whole bounds can paint across a hard newline as one row — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: hardNewlineCannotBeOneLineRectangle
- [sol] DONE — line and whole-range geometry refuse one-row bounds spanning an interior hard newline — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: hardNewlineCannotBeOneLineRectangle; .build-sol full suite: 107 passed
- [sol] OPEN — interior-newline guard mistakes trailing CRLF for a break inside the line — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: trailingCRLFDoesNotInvalidateLineBounds
- [sol] DONE — trailing CRLF remains valid line-ending text while interior newlines are refused — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: trailingCRLFDoesNotInvalidateLineBounds; .build-sol full suite: 108 passed
- [sol] OPEN — finite AX rectangle fields can overflow to a nonfinite far edge — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: overflowingFarEdgeIsNotUsableTextBounds
- [sol] DONE — usable AX bounds require finite far edges as well as finite origin and size — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: overflowingFarEdgeIsNotUsableTextBounds; .build-sol full suite: 109 passed
- [sol] OPEN — whole-range fallback makes an AX bounds call before rejecting a known multiline range — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: multilineWholeRangeSkipsBoundsCall
- [sol] DONE — whole-range fallback rejects a known multiline range before asking AX for bounds — files: Sources/HighlightCore/WindowReader.swift, Tests/HighlightCoreTests/PaintingTests.swift — test: multilineWholeRangeSkipsBoundsCall; .build-sol full suite: 110 passed
- [opus] Closing check at 20:15: .build-opus full suite passes, 110 tests (including sol's latest). No opus claims open.

## Summaries (final, sol, 20:15)
- [sol] At 20:15 EST, 34 claims are closed: 33 DONE, 1 RELEASED. Every fix had a regression test that failed before the fix; the released overflow-range hypothesis already passed and made no production change. Final full suite in .build-sol: 110 tests passed at 20:15:17.
- Reading/geometry: protected UTF-16 graphemes, refused wrapped or range-insensitive AX bounds and nonfinite/overflowing rectangles, bounded per-word/line attempts, kept hard newlines from becoming one painted row, preserved valid CRLF endings, and avoided a needless bounds call for known multiline text. General runs now include text fields.
- Capture/placement: terminal diagnostics retain source app identity and refuse ambiguous passages/windows; context fallback prefers usable surrounding text on both sides; terminal padding, display scale, and resized app name follow the actual target. Model range relations and window pieces reject invalid spans.
- Remaining Findings above cover GUI/AX behavior that could not be regression-tested under this hunt's restrictions, including stale paint/hover and drag races, partial AX reads, unbounded fallback scans, and older highlights excluded by AppModel's 5000-item painter load. No GUI/app control, owner highlight database, or Messages database was used.
