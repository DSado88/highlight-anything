# Vision quest: what Highlight Anything really is

2026-12-07. Sources: three web research passes (similar projects, Reddit/HN/forum complaints, adjacent problems). Quotes are verbatim from the linked pages. The vision-quest method file named by the skill (`sage-lens/.../SKILL.md`) was not found on this Mac, so this follows the method's spirit: dissolve assumptions, look across fields, go meta, rather than its exact steps.

## 1. The landscape: nobody does the whole loop

| Part of the loop | Who does it | What they lack |
|---|---|---|
| Durable quote anchor | Hypothesis / W3C Web Annotation (quote + prefix/suffix, fuzzy match), Memex, Readwise, Glasp | Browser and PDF only. Omnivore is dead (Nov 2024). |
| Capture everything | screenpipe (22.7k stars, source-available), Microsoft Recall, OpenRecall. Rewind is dead: Meta bought it and recording stopped Dec 2025. | Knows nothing about *the passage you cared about*, and can't take you back to it. Recall returns only to the document, only in apps that opt in, only on Windows. |
| Boxes that follow text in other apps | TextWarden (grammar underlines in any app), Homerow/Shortcat/Neru (keyboard hints) | Short-lived: nothing is saved. |
| Return to source | Hookmark | Per-app URL schemes; to the passage only in PDF apps. |
| Agent pointing | Clicky (8.1k stars, MIT), AIPointer, bigarrow, annotate MCP | Screen coordinates: gone the moment the window scrolls. |

Academic lineage: Phelps & Wilensky, "Robust Intra-document Locations" (2000), and Brush et al., "Robust Annotation Positioning" (MSR, 2001). Both assume a document model; nothing published covers anchoring across native apps.

**The white space is the combination:** a user-chosen quote anchor outside the DOM, repainted live whenever the text is back on screen, with a way back to apps that have no URLs, and agent marks pinned to *content* rather than coordinates. This app is the only thing found that does all four.

## 2. What people complain about, ranked

1. **Long AI chats: can't find or keep the good answer.** The most posts and the newest (2025–26).
   - "Scroll through tons of messages like I'm on an archaeological dig" (r/ClaudeAI).
   - "I wish I could highlight stuff in the chats… at the moment I'm right clicking… saving in Google Keep" (r/ChatGPT).
   - OpenAI forum highlight request: 50 likes, 3.5k views. Bookmark-a-message request: 20 likes.
   - "hold the exact facts somewhere the conversation can't compress them" (r/ChatGPT, Sep 2026).
2. **Re-finding one message in Teams, Slack, or iMessage.** Frustration for years.
   - "Teams Chat has always had the worst search I have ever seen."
   - iMessage: "The only way I found is to LIKE a message and then search with the keyword 'like'."
   - "It's nearly 2027 and their messaging app still can't do this basic feature" (r/ios, Dec 2026).
3. **One highlight layer for everything.**
   - "I could find an article again, but not the paragraph I wanted."
   - "Gmail highlighting is a weirdly big gap."
   - "my brain is scattered across too many apps" (r/PKMS, 84 points).
4. **Total recall feels creepy; people want deliberate capture.**
   - "I would rather have everything deleted by default… opt in for saving things locally" (HN, Rewind launch).
   - Rewind users are now stranded: "Hoping for a real Rewind alternative."
5. **Where a quote came from.** Academics: "I don't remember which book/page a specific reference was."
6. **AI pointing at the screen.** No organic complaints found, yet Clicky has 8.1k stars. Demand for a new kind of interaction shows up as adoption, not as complaints.

## 3. Dissolving the assumptions

**"It's a highlighter."** It is an *address system for text in apps that have no addresses*. A highlight is one verb on top of it. The same machinery (find this passage by its words, know where it is on screen, get back to its source) supports other verbs:

| Verb | What it means | Already have? |
|---|---|---|
| keep | your highlight | yes |
| point | agent says "look here" | yes (`hl show`) |
| resume | "I was reading here" | almost: one mark per window |
| cover | hide this during a screen share | new: same rects, opaque |
| wait for | tell me when these words appear | half: pending pointers already wait for words |
| cite | quote with app, thread, time, way back | yes, it's the locator |
| walk | numbered steps across apps | half: pointer labels 1..n |

**"The user is the author."** Agents already author marks. The deeper shape is a two-way shared layer: you mark what matters to you, the agent reads it; the agent marks what it means, you see it. In linguistics this is *deixis*: the ability to say "this one" and have both sides know which. Humans and agents currently lack shared deixis across apps. That is the whole of Clicky's appeal, and Clicky does it with coordinates that go stale.

**"Highlights are about the past."** A pending pointer is a highlight of the *future*: it waits for words that aren't on screen yet. Generalise it: "when 'FAILED' appears in any terminal", "when my name appears in Teams", "when Claude asks permission". That is grep over the visible screen, which nobody offers. This is speculative: no complaints were found for it, only the fact that the engine already exists.

**"The library is for re-reading."** The strongest complaint about AI chats is not re-reading, it is *memory the model can't compress away*. A library of hand-picked passages with notes, readable by agents (over MCP or `hl list --json`), is curated memory: the opposite of Recall's "keep everything". It answers the creepiness complaint and the forgetting complaint in one move.

**Going meta:** this very project's development loop is the use case. In this conversation the user reviewed agent work in a terminal and asked "where". A Claude Code issue asks for the same thing: "The transcript explains the changes in long prose that is detached from the lines it describes… the slowest and most error-prone part of reviewing agent output" (anthropics/claude-code#85769, closed by the stale bot). Pointers with notes pinned to the lines an agent changed are a direct answer, and the user already has a highlights system for Claude conversations (gloss), which this could feed.

## 4. Across fields

- **Stigmergy** (ants coordinating by leaving marks in the environment, not by messaging each other): agents and people coordinating through marks left *on the text itself* rather than in chat. Pending pointers are pheromone trails.
- **Memex associative trails** (Vannevar Bush, 1945): an ordered chain of passages across sources. Here: numbered pointers that step through Outlook → Teams → terminal. That is a walkthrough or tutorial, the thing WalkMe and Pendo sell for the web only and that people call "a popup or cookie banner you just wanna close".
- **Marginalia**: notes belong *beside* the passage, not in a separate app. The library does this; the next step is showing the note on hover over the painted mark in the source app.
- **Reading rulers** for dyslexia and ADHD stay fixed to the screen, so the line moves out from under them. A ruler locked to the line you are on, which survives switching apps, is a small step from what this app already does. Screen-reader users lose their place in long documents ("the coherence of the document's reading is lost", Obsidian forum).
- **Presenting**: Zoom annotations are pinned to the screen, so they slide off the text when you scroll ("displays annotation in the wrong place"). An overlay locked to the text fixes this, *if* sharing captures our overlay (see risks).

## 5. Where to aim (ranked by evidence × fit × cost)

1. **Beachhead: "keep the good answer" for AI chats.** The loudest, newest pain, and the app already works in the ChatGPT and Claude apps and in Claude Code terminals. The gap: ChatGPT needs `--force-renderer-accessibility`. Detect that, and offer the relaunch from inside the app. The pitch: *star any passage of any AI chat, in any app, and find it again, without recording your screen.*
2. **Agents read your highlights.** `hl list --json` plus a small MCP server: "what did I mark about pricing?", "use my highlighted constraints". Cheap, and unique: curated memory instead of surveillance.
3. **Message bookmarks** for iMessage, Teams, and Slack, with return to the message (Messages already works). Name it plainly: "bookmark any message".
4. **Agent review pointers**: Claude Code marks the lines it changed, each with a note saying why. The CLI is built; the gap is a hook or skill that makes agents use it.
5. **Trails**: ordered pointer sets you can step through (next/previous), across apps. Tutorials and support for native apps.
6. **Cover during screen share.** Only if testing shows our overlays get captured; a single leaked frame defeats it, so it carries liability.
7. **Watch for words** (tripwires): try it on yourself first, since there's no outside evidence yet.

## 6. Risks that could end it

- **Platform:** OpenAI, Anthropic, Apple or Microsoft ship native highlights or bookmarks. Answer: be the layer *across* vendors; no one vendor will do that.
- **Accessibility fragility:** the ChatGPT flag, Electron opt-in, terminal caches. Answer: pixel tracking for position, accessibility for identity (already the design), plus per-app recipes.
- **Trust:** it asks for Accessibility *and* Screen Recording, the same permissions that made Recall toxic. Answer: everything stays local, nothing is captured until you press the key, and pixels are never stored. Say this up front.
- **Sharing needs a backend**, which works against the local-only promise. Keep it later and optional.
- **Screen-share capture** (6 above) is untested: whole-screen sharing probably captures our overlay windows, single-window sharing probably doesn't.

## Sources

- Projects: Hypothesis fuzzy anchoring https://web.hypothes.is/blog/fuzzy-anchoring/ · Memex https://github.com/WorldBrain/Memex · screenpipe https://github.com/screenpipe/screenpipe · Clicky https://github.com/farzaa/clicky · Recall dev docs https://learn.microsoft.com/en-us/windows/apps/develop/windows-integration/recall/ · Hookmark https://hookproductivity.com/help/integration/copy-selection-and-link/ · Phelps & Wilensky https://dlib.org/dlib/july00/wilensky/07wilensky.html
- Complaints:
  - r/ClaudeAI https://www.reddit.com/r/ClaudeAI/comments/1o2g2ro/
  - r/ChatGPT https://www.reddit.com/r/ChatGPT/comments/1o2ssz0/ and https://www.reddit.com/r/ChatGPT/comments/1warycq/
  - OpenAI forum https://community.openai.com/t/highlight-functionality-in-chatgpt-responses/830370 and https://community.openai.com/t/add-ability-to-bookmark-favorite-a-message-in-any-chat-thread/1086947
  - r/teams https://www.reddit.com/r/teams/comments/12qujgl/
  - r/iphone https://www.reddit.com/r/iphone/comments/80vcph/ · r/ios https://www.reddit.com/r/ios/comments/1yd7dm1/
  - r/macapps https://www.reddit.com/r/macapps/comments/1wxk50n/
  - r/PKMS https://www.reddit.com/r/PKMS/comments/1qjv6oz/
  - HN Rewind https://news.ycombinator.com/item?id=33423386
  - Claude Code issue https://github.com/anthropics/claude-code/issues/85769
  - Zoom annotation bug https://devforum.zoom.us/t/fix-the-darn-bug-of-annotation-displaying-at-the-wrong-place/97930
  - Obsidian screen reader https://forum.obsidian.md/t/screen-reader-fails-reading-long-text/58020
- Caveat: several of the AI-chat posts were written by people building their own tool (real pain, weaker evidence). Reddit coverage leans on Reddit's own search.
