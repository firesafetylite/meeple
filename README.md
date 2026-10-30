# Meeple

A native Mac app (SwiftUI, macOS 14+) where you keep several AI bots. Each bot has its own
name, job, color, icon and chat history. Version 0.1: plan steps 1 to 4.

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
- Everything else is saved as JSON (step 3):

```
~/Library/Application Support/Meeple/
  settings.json                 model, server address, selected bot (no key)
  bots/<bot-id>/bot.json        name, job, color, icon, unread
  bots/<bot-id>/chat.json       that bot's messages
```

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
MEEPLE_FAKE_PROVIDER=1 build/Meeple.app/Contents/MacOS/Meeple
# Keep data somewhere else (e.g. a throwaway folder) instead of Application Support.
MEEPLE_DATA_DIR=/tmp/meeple-play build/Meeple.app/Contents/MacOS/Meeple
```

You can also open `Package.swift` in Xcode and run the `Meeple` scheme.

## Code layout

- `Sources/MeepleCore/` — everything testable: `Models.swift` (Bot, ChatMessage, AppSettings,
  system prompt), `Storage.swift` (JSON files), `Secrets.swift` (Keychain), `SSEParser.swift`,
  `ChatProvider.swift` (protocol, xAI/OpenAI-compatible provider, offline fake),
  `ChatViewModel.swift` (one bot's chat), `AppModel.swift` (bot list, selection, settings).
- `Sources/Meeple/` — SwiftUI views: app, sidebar, chat, bot editor sheet, settings.
- `Tests/MeepleCoreTests/` — unit tests (see TESTING.md).

## Defaults chosen for the plan's open questions

1. Who it's for: just the owner for now (single user, no accounts).
2. AI provider: xAI Grok first, with the owner's own API key. Default model `grok-4`, changeable in Settings.
3. First connector (later): GitHub.
4. Signing: no paid Apple Developer account assumed. The app is ad-hoc signed locally (`codesign --sign -`).
5. When bots run: only while the Mac is awake and the app is open.
6. Look: clean, simple native macOS look; plain text "Meeple" logo, no custom artwork yet.
7. Roles: every bot is equal; no lead bot yet.

Platform: macOS 14+, Swift only, no third-party dependencies.

## Known limits and risks

- Ad-hoc signing changes with every build, so after a rebuild macOS may ask once to let
  Meeple read its Keychain item. Click "Always Allow". A real Developer ID would fix this.
- Not yet tried against the live xAI API; streaming is tested against a mock server.
- Chats are stored as one JSON file per bot and rewritten on each message. Fine for normal
  use; very long chats may want SQLite later.
- No markdown rendering in messages yet.

## What's next (designed for, not built)

- Per-bot memory (a `memory/` folder inside each bot's folder).
- Tools with an approval card before anything runs.
- Bot-to-bot messages through a router with hop and rate limits.
- Connectors over MCP (GitHub first).
- A background helper so routines can run when the window is closed.
- Routines (scheduled jobs) and group rooms with several bots.
- More providers behind `ChatProvider`.
