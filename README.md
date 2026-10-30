# Meeple

A native Mac app (SwiftUI, macOS 14+) where you keep several AI bots. Each bot has its own
name, job, color, icon, memory and chat history. Version 0.2: plan steps 1 to 6.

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
- Everything else is saved as plain files (step 3):

```
~/Library/Application Support/Meeple/
  settings.json                 model, server address, selected bot (no key)
  bots/<bot-id>/bot.json        name, job, color, icon, unread
  bots/<bot-id>/chat.jsonl      that bot's messages, one JSON object per line (appended)
  bots/<bot-id>/memory.json     that bot's memory notes
  bots/<bot-id>/files/          files written by approved tools
  team/messages.jsonl           every bot-to-bot message (sender, receiver, task, text, time)
  usage.json                    today's request and token count for the daily budget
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
./scripts/build-app.sh            # builds build/Meeple.app (release, ad-hoc signed)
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

## Code layout

- `Sources/MeepleCore/` — everything testable: `Models.swift` (Bot, ChatMessage, AppSettings,
  system prompt, memory notes, approval info), `JSONValue.swift`, `Storage.swift` (files, JSONL, migration),
  `BotMemory.swift`, `Tools.swift` (tool protocol, registry, built-in tools), `Secrets.swift` (Keychain), `SSEParser.swift`,
  `ChatProvider.swift` (protocol, xAI/OpenAI-compatible provider, offline fake),
  `ChatViewModel.swift` (one bot's chat and the tool loop with approvals), `AppModel.swift`
  (bot list, selection, settings, memories, Pause All), `Team.swift` (limits, team messages,
  feed grouping, daily usage meter), `TeamRouter.swift` (the router and the `message_bot` tool).
- `Sources/Meeple/` — SwiftUI views: app, sidebar, chat (with approval cards, hand-off and bot-message rows), team feed, memory sheet, bot editor sheet, settings.
- `Tests/MeepleCoreTests/` — unit tests (see TESTING.md).

## Defaults chosen for the plan's open questions

1. Who it's for: just the owner for now (single user, no accounts).
2. AI provider: xAI Grok first, with the owner's own API key. Default model `grok-4`, changeable in Settings.
3. First connector (later): GitHub.
4. Signing: no paid Apple Developer account, and Meeple is just for the owner for now. The app is
   ad-hoc signed locally (`codesign --sign -`) and not signed or notarized for distribution.
   Private updates will come later through Sparkle. Sparkle is not added yet.
5. When bots run: only while the Mac is awake and the app is open.
6. Look: clean, simple native macOS look; plain text "Meeple" logo, no custom artwork yet.
7. Roles: every bot is equal; no lead bot yet.

Platform: macOS 14+, Swift only, no third-party dependencies.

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
- A loop pause is not saved, so restarting Meeple clears it. Hop/rate history is saved.
- Token counts for the budget are estimates (characters ÷ 4), not the provider's bill.
- If the receiving bot is busy answering you, the sender waits for it (up to 5 minutes).
- The hop limit counts every hand-off in a task (depth and breadth), not just chain length.
- A bot can't message a bot that is already waiting in the same chain (prevents deadlock).

## What's next (designed for, not built)

- Sparkle for private updates.
- Connectors over MCP (GitHub first).
- A background helper so routines can run when the window is closed.
- Routines (scheduled jobs) and group rooms with several bots.
- More providers behind `ChatProvider`.
