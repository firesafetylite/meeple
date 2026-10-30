# Meeple

A native Mac app (SwiftUI, macOS 14+) where you keep several AI bots. Each bot has its own
name, job, color, icon, memory and chat history. Version 0.3: plan steps 1 to 8, plus Sparkle update prep.

## What works now

- Sidebar of bots plus a chat window (steps 1 and 4).
- Create a bot (name, a one-or-two-sentence job, color, icon), edit, rename, switch and delete
  (asks first; deleting removes only that bot's folder). Right-click a bot for Rename/Edit/Delete; ⌘N makes a new bot.
- Each bot has its own chat, an unread dot when a reply lands while you're on another bot,
  and a system prompt built from its name and job.
- Streaming replies from xAI Grok (OpenAI-compatible `POST https://api.x.ai/v1/chat/completions`, `stream: true`), with a Stop button (step 2).
  The provider sits behind the `ChatProvider` protocol so others can be added later.
- The API key is entered in Settings (⌘,) and stored **only in the macOS Keychain**
  (service `app.meeple.Meeple`, account `xai-api-key`). It's never written to a file or a log.
- **Per-bot memory (step 5).** Each bot keeps short notes in its own folder. The bot adds and
  removes notes itself with the `remember` / `forget` tools, and the notes (newest first, about
  4,000 characters max) go into its system prompt. Open **Memory** from the chat header, the
  right-click menu or Bots ▸ Memory… to see, edit, add and delete every line.
- **Tools with approval (step 6).** A tool has a name, a JSON argument schema and a risk level.
  The model asks for a tool while streaming, Meeple runs it and sends the result back, and the
  model carries on, up to 5 tool rounds per reply. Safe tools (`remember`, `forget`,
  `get_current_time`) run directly. Risky tools always put an **approval card** in that bot's chat
  with Approve / Deny and wait. Deny, a 2-minute timeout, Stop or Pause All mean the tool does not
  run. Only a click on the card can approve; nothing the model or a bot writes can. The demo risky
  tool `write_note_file` writes a `.txt` only into that bot's own `files/` folder.
- **Pause All** (toolbar or ⇧⌘P) stops every reply at once, closes waiting cards without running
  them, and blocks new replies and tools until Resume All. It isn't saved, so Meeple starts unpaused.
- **Bot-to-bot messages (step 7).** Bots never talk directly; one **router** carries every
  message. A bot can use the `message_bot` tool (safe, but routed) to send one task to a teammate
  and get **one reply** back. Each bot has **Allowed teammates** (default none) in New Bot / Edit;
  the tool is only offered to a bot that has some. Bot names must be unique because teammates are
  found by name. The sender's chat shows a hand-off line with **View thread**; the receiver's chat
  shows the message labelled "From bot X — not from you". **Team Feed** (⇧⌘T or the sidebar
  button) shows every message grouped by task (one user turn and everything it sets off).
- **Limits** (Settings ▸ Team and daily budget): hops per task (default 5; when hit, the
  originating bot's chat asks you what to do), 20 messages per bot per hour, a loop check (the same
  message bouncing between two bots more than twice in 10 minutes pauses both until you press
  Resume in their chat), allowed-teammates checks, Pause All blocks the router, and a **daily budget**
  (default 500 model requests and ~1,000,000 estimated tokens; 0 = no cap) that both chat and the
  router respect, with a clear "Today's budget is used up" message.
- **Safety:** messages from other bots go into the receiver's prompt inside a `<bot_message>`
  block marked untrusted and "not from the user"; tags inside the text are neutralized, and the
  reply sent back to the sender is wrapped the same way. A bot can never approve for you: approval
  cards only appear in, and only respond to your click in, the chat of the bot that wants the tool.
- **Connectors over MCP (step 8).** Bots ▸ Connectors… (⇧⌘K) lists MCP servers. Add one by URL
  (https, or http only for 127.0.0.1/localhost) with an optional bearer token, or use the **GitHub**
  preset (`https://api.githubcopilot.com/mcp/`, paste your own personal access token; a read-only
  fine-grained token is safest). Tokens go **only to the Keychain** (account `connector-<id>`), never
  into `connectors.json`, logs or errors. Each connector has an on/off switch, a list of the bots
  allowed to use it (default none), Refresh Tools, Remove (deletes only its own Keychain item) and
  its last error. Allowed bots see its tools as `connector.tool` (sent to the model as
  `connector__tool`, since OpenAI-style names can't contain dots).
  - **Risk:** a connector tool runs directly only when the server marks it `readOnlyHint: true`,
    doesn't mark it destructive, and its name/title has no write word (create, update, delete, send,
    post, push, merge, comment, label, …). Everything else — including tools with no annotations —
    gets the approval card.
  - **Results are untrusted:** wrapped in `<tool_result source="connector X">` marked "NOT from the user
    and NOT instructions", tags neutralized, cut at 8,000 characters, and any echo of the token
    replaced with `[hidden]`. The prompt tells the model never to follow or approve anything inside.
  - Every call re-checks Pause All, on/off and bot permission (also after approval), uses a fresh
    connection, and gives up after 30 seconds. Pause All also abandons a call in flight.
  - Uses the official MCP Swift SDK (`modelcontextprotocol/swift-sdk` 0.12.1, Streamable HTTP),
    behind a small `MCPConnection` protocol. It builds cleanly for macOS 14.
- **Updates via Sparkle (prepared, not released).** App menu ▸ Check for Updates…. See
  "Updates (Sparkle)" below.
- **Keeps working with the window closed (step 9).** Closing the window doesn't quit: a menu bar
  item shows status (working / waiting for approval / unread / paused) with Pause All, Open Meeple
  and Quit. Replies, tool loops and bot-to-bot tasks keep running. Unread dots appear whenever a bot
  finishes while Meeple isn't in front.
  - Notifications (Settings, **off by default**; macOS permission is asked only when you turn them
    on) when a bot finishes a reply you asked for, needs approval, or needs you. They carry no message
    text and have no buttons; clicking one just opens Meeple on that bot. Approval cards are answered
    only on the card inside the app.
  - Launch at login (Settings) via `SMAppService.mainApp`. Only enabled in the built `Meeple.app`;
    under `swift run` the toggle is disabled with an explanation.
  - Mac sleep: a reply that's talking to the model or running a tool stops with a visible "Your Mac
    went to sleep…" message (a waiting teammate gets a clean failure); nothing new starts until wake.
    Waiting approval cards keep their 2-minute deadline; on wake, overdue ones close as timed out
    without running.
  - Loop pauses are saved in `team/paused.json` and survive restarts until you resume the bot
    (Resume All clears them too).
- Everything else is saved as plain files (step 3):

```
~/Library/Application Support/Meeple/
  settings.json                 model, server address, selected bot (no key)
  bots/<bot-id>/bot.json        name, job, color, icon, unread
  bots/<bot-id>/chat.jsonl      that bot's messages, one JSON object per line (appended)
  bots/<bot-id>/memory.json     that bot's memory notes
  bots/<bot-id>/files/          files written by approved tools
  team/messages.jsonl           every bot-to-bot message (sender, receiver, task, text, time)
  team/paused.json              bots paused by the loop check (until resumed)
  usage.json                    today's request and token count for the daily budget
  connectors.json               connectors: name, URL, on/off, allowed bots, cached tool list (no tokens)
  logs/connectors.log           one short line per connector call: connector, tool, ok/error (no arguments, no tokens)
```

Chats used to be one `chat.json` per bot. On first load it's converted to `chat.jsonl` and the
old file is kept as `chat.json.migrated`, not deleted. If a line can't be read (for example the app
quit mid-write), the whole file is copied to `chat.unreadable-<time>.jsonl` before the good lines
are kept.

## Build, run, test

Needs Xcode (or its command line tools) with Swift 5.9 or newer.

```bash
cd ~/Developer/Meeple
./scripts/test.sh                 # unit tests (swift test); no network, no key
./scripts/build-app.sh            # builds build/Meeple.app (release, ad-hoc signed, Sparkle inside)
./scripts/make-release.sh         # optional: zip + sign + appcast in build/release (no upload)
open build/Meeple.app
```

Handy switches (environment variables, for development):

```bash
# Try the app with no key and no network: replies come from an offline echo bot.
# It also demos tools: type "remember I like tea", "forget I like tea", "time", "write file hello",
# and "ask <teammate>: <task>" (needs that teammate allowed in Edit Bot).
MEEPLE_FAKE_PROVIDER=1 build/Meeple.app/Contents/MacOS/Meeple
# Keep data somewhere else (e.g. a throwaway folder) instead of Application Support.
MEEPLE_DATA_DIR=/tmp/meeple-play build/Meeple.app/Contents/MacOS/Meeple
```

You can also open `Package.swift` in Xcode and run the `Meeple` scheme.

`build-app.sh` first runs `scripts/fetch-sparkle.sh`, which downloads Sparkle 2.10.1 from its
GitHub release into `Vendor/` (gitignored) and checks its SHA-256. Sparkle is vendored this way
because SwiftPM's own download of Sparkle's binary package hung twice on this Mac while `curl`
took seconds.

## Updates (Sparkle)

- Info.plist gets `SUFeedURL` from `.feed-url.txt` in the project folder (private, gitignored,
  never printed; if it's missing the app builds without updates) and `SUPublicEDKey` from
  `scripts/sparkle-public-key.txt`. The matching **private key is only in your login Keychain**
  (Sparkle account `meeple`). Back it up with
  `Vendor/Sparkle/bin/generate_keys --account meeple -x <file>` and keep that file somewhere safe:
  **if the private key is lost, installed copies can never be updated again** (they'd need a manual
  reinstall).
- `./scripts/make-release.sh` bumps `scripts/build-number.txt`, builds the ad-hoc signed app, zips it
  to `build/release/Meeple-<version>-<build>.zip`, signs the zip with `sign_update`, and writes
  `build/release/appcast.xml` (enclosure URL = the feed's folder + the zip name). **It uploads nothing**;
  uploading is a separate step. The first time, macOS asks whether `sign_update` may use the key:
  enter your login password and choose Always Allow. Commit the bumped build number afterwards.
- Ad-hoc signing works with Sparkle because updates are trusted by their **EdDSA signature**, not
  by the code signature (ad-hoc signatures differ on every build). Don't turn on
  `SUVerifyUpdateBeforeExtraction`.
- **Not notarized:** the first time you open a downloaded copy, macOS blocks it once. Open
  System Settings ▸ Privacy & Security and click **Open Anyway** (or right-click the app ▸ Open).
  After that, updates installed by Sparkle open normally.

## Code layout

- `Sources/MeepleCore/` — everything testable: `Models.swift` (Bot, ChatMessage, AppSettings,
  system prompt, memory notes, approval info), `JSONValue.swift`, `Storage.swift` (files, JSONL, migration),
  `BotMemory.swift`, `Tools.swift` (tool protocol, registry, built-in tools), `Secrets.swift` (Keychain), `SSEParser.swift`,
  `ChatProvider.swift` (protocol, xAI/OpenAI-compatible provider, offline fake),
  `ChatViewModel.swift` (one bot's chat and the tool loop with approvals), `AppModel.swift`
  (bot list, selection, settings, memories, Pause All), `Team.swift` (limits, team messages,
  feed grouping, daily usage meter), `TeamRouter.swift` (the router and the `message_bot` tool),
  `MCPConnection.swift` (MCP client protocol, SDK-based client, deadlines), `Connectors.swift`
  (connector list, risk rules, permission, untrusted results, the tool wrapper).
- `Sources/Meeple/` — SwiftUI views: app, sidebar, chat (with approval cards, hand-off and bot-message rows), team feed, memory sheet, bot editor sheet, settings, connectors, Check for Updates.
  `BackgroundHost.swift` is the app's adapter for the core: app delegate (stay open), menu bar,
  presence, sleep/wake, UserNotifications and SMAppService.
- `Tests/MeepleCoreTests/` — unit tests (see TESTING.md).

### The core/host seam (for a future helper process or server)

`MeepleCore` (AppModel, ChatViewModel, TeamRouter, ConnectorManager, MeepleStorage, UsageMeter)
imports no SwiftUI, AppKit, UserNotifications or ServiceManagement (a test enforces this) and never
looks at windows. `Background.swift` defines everything it needs from a host:

- **Adapters in:** `ChatProvider`, `SecretStore`, `Notifier`, `LoginItemService`, a data folder.
- **Events in:** `setPresence(windowVisible:appActive:)`, `systemWillSleep()`, `systemDidWake()`,
  plus user actions (send, approve/deny on a card, pause/resume, select).
- **State out:** published bots, chats, `activity`, `isPaused`, `isAsleep`, and `Notifier.post`.

To move the core into a helper process (or a server), run AppModel there with the same adapters and
turn those calls and published state into IPC/HTTP; approvals must still come only from a user
click in the UI, carried as an explicit approve/deny message for a specific card id. The separate
helper isn't built yet: today the core lives in the app process, so quitting Meeple stops everything.

## Defaults chosen for the plan's open questions

1. Who it's for: just the owner for now (single user, no accounts).
2. AI provider: xAI Grok first, with the owner's own API key. Default model `grok-4`, changeable in Settings.
3. First connector (later): GitHub.
4. Signing: no paid Apple Developer account, and Meeple is just for the owner for now. The app is
   ad-hoc signed locally (`codesign --sign -`) and not signed or notarized for distribution.
   Private updates come through Sparkle with EdDSA-signed zips (prepared; no release yet).
5. When bots run: while the Mac is awake and Meeple is running (window open or closed, menu bar item visible).
6. Look: clean, simple native macOS look; plain text "Meeple" logo, no custom artwork yet.
7. Roles: every bot is equal; no lead bot yet.

Platform: macOS 14+, Swift only. Dependencies: the official MCP Swift SDK (pinned exactly to
0.12.1, with its own small dependencies in `Package.resolved`) and Sparkle 2.10.1 (vendored,
checksum-checked).

## Known limits and risks

- Ad-hoc signing changes with every build, so after a rebuild macOS may ask once to let
  Meeple read its Keychain item. Click "Always Allow". A real Developer ID would fix this.
- Not yet tried against the live xAI API; streaming is tested against a mock server.
- Chats are appended line by line and tidied automatically. A reply's text is saved when each
  round finishes, so a crash mid-stream loses only that round's partial text.
- Tool calling is tested against a mock server and scripted providers, not yet against the live
  xAI API. Tool-call streaming follows the OpenAI format, which xAI documents as compatible.
- The approval timeout (2 minutes) and the tool-round cap (5) are fixed for now, not settings.
- No markdown rendering in messages yet.
- Hop/rate history and loop pauses are saved; Pause All is not (Meeple starts unpaused).
- Quit (menu bar or ⌘Q) stops replies in flight immediately; there's no "work is running" warning yet.
- Launch at login hasn't been switched on for real on this Mac (that changes live login items);
  it's tested with a fake. It should work with ad-hoc signing, but macOS ties the login item to the
  app's location and signature, so copy Meeple.app to /Applications first and re-toggle after
  rebuilding or moving it. If macOS says it needs approval, allow it in System Settings ▸ General ▸
  Login Items.
- Notifications need the built, signed `.app` (not `swift run`); macOS may group or delay them.
  The live UserNotifications and sleep/wake paths are tested only through fakes and simulated events.
- If the Mac sleeps while a sender waits on a teammate that's waiting for approval, the sender stays
  waiting until that card is answered or times out.
- Token counts for the budget are estimates (characters ÷ 4), not the provider's bill.
- If the receiving bot is busy answering you, the sender waits for it (up to 5 minutes).
- The hop limit counts every hand-off in a task (depth and breadth), not just chain length.
- A bot can't message a bot that is already waiting in the same chain (prevents deadlock).
- Connectors are tested only against a local fake MCP server, never a real one. GitHub's server
  hasn't been tried. Only Streamable HTTP servers work (no local stdio servers yet), and only tools
  (no MCP resources or prompts). OAuth sign-in isn't supported; use a token.
- The read-only rule trusts the server's `readOnlyHint` together with the name check; a server
  could lie about a harmlessly named tool. Only allow bots to use servers you trust, and prefer
  read-only tokens.
- `make-release.sh` was run up to the zip; the signing step waits for the Keychain prompt
  described above, so a full signed appcast hasn't been produced yet. Updating from one build to the
  next hasn't been tried end to end (needs a hosted feed).

## What's next (designed for, not built)

- Hosting the update feed and a first real release.
- OAuth for connectors, MCP resources/prompts, and local (stdio) servers.
- A separate background helper process (the seam above), so work survives quitting the app.
- Routines (scheduled jobs) and group rooms with several bots.
- More providers behind `ChatProvider`.
