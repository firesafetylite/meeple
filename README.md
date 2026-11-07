# Meeple

A native Mac app (SwiftUI, macOS 14+) where you keep several AI bots. Each bot has its own name,
job, color, animated face, model, memory, chat history and workspace folder. Bots can work
together, run on a schedule, and keep going with the window closed.

**Branches:** work on `dev`, promote to `main` when it's tested — see [BRANCHES.md](BRANCHES.md). `main` is
what gets built for the Mac.

## Features

### Bots and chats
- Sidebar of bots and group chats. Create (⌘N), edit (⌥⌘,), rename, pause, delete (asks first).
- Each bot has an animated meeple face (blinks, looks around, tilts, hops) that sleeps when idle.
- Replies stream in like Messages bubbles, with Markdown, a Stop button, reactions, reply quotes
  and copy from the message menu. An unread dot shows when a bot answers while you're elsewhere.
- Pictures: paste, drop or attach up to 4 images per message (shrunk before sending).
- @-mentions in chats and group chats.
- **Model per bot.** Each bot can use its own model (Edit Bot); empty means the app default.
- **Memory.** Each bot keeps short notes (the `remember` / `forget` tools). Bots ▸ Memory… (⇧⌘M)
  shows, edits, adds and deletes every note.
- **Search** across all chats: Bots ▸ Search… (⇧⌘F).

### Group chats and teammates
- **Group chats** (Bots ▸ New Group Chat…, ⇧⌘N): you and several bots in one room; bots answer
  each other with @Name and can post to the group.
- **Teammates.** A bot can hand a task to an allowed teammate (`message_bot`) and get an answer
  back. Allowed teammates are set per bot (default none). Messages from other bots are marked
  untrusted, "not from you". ⌥⌘T shows or hides the team activity panel, which lists recent
  hand-offs; ⌃C expands or collapses bot-to-bot exchanges in a chat.
- **Limits** (Settings ▸ Team and daily budget): hops per task, messages per bot per hour, a loop
  check that pauses two bots bouncing the same message, and a **daily budget** of requests and
  estimated tokens that chats, teammates and routines all respect.

### Workspace files and commands
- Each bot has a workspace folder. Tools: `list_files`, `read_file`, `write_file`, `run_command`.
- Anything that changes things (writing files, running commands, connector actions that write)
  shows an **approval card** with Approve / Deny / Always allow. Deny or a 2-minute timeout means
  it doesn't run. Nothing a bot writes can approve for you.
- Tool steps in a reply are grouped into one collapsible line; failures are shown plainly.
- Settings:
  - **Keep bot commands in a sandbox** (on by default): an approved command can only write in that
    bot's workspace (and temp folders) and can't read Meeple's data folder, SSH keys or other
    secret folders.
  - **Let bots use files outside their workspace** (off by default). Secret folders stay off limits.
  - **Always allow everything (never ask)** (off by default), plus per-tool "Always allow" from a
    card, listed in Settings with "Ask again".

### Routines
- Bots ▸ Routines… (⇧⌘R): give a bot a prompt to run daily, weekly, or every N hours.
- A scheduled message shows a "Scheduled: <name>" label in the chat.
- Routines **never auto-approve**: a routine (and any teammate it asks) still waits for your card,
  even with "always allow" on. They skip paused bots, a busy bot, and a used-up budget. A run
  missed while the Mac was asleep or Meeple was closed runs once on the next chance.

### Quick launcher
- Press **⌃⌥Space** anywhere to open a small panel: type to pick a bot, Return to choose, type a
  message and send. ↑/↓ move, Esc closes, ⌘Return or ⌘O opens the full chat. Shows the reply or
  "Waiting for your approval". Turn it off in Settings ▸ Quick launcher. No Accessibility
  permission is needed.

### Export and import
- Bots ▸ Export Bot… (selected bot), Export All…, Import….
- A `.meeple` file is plain JSON with each bot's name, job, color, icon, model, teammates (by
  name), memory notes and, only if you tick **Include chat history**, its chat text. Chat text can
  contain anything you typed, so keep exported files private (they're saved readable only by you).
- **Never exported:** API keys, connector tokens, `secrets.json`, `connectors.json`, settings,
  workspace files, routines and the activity log.
- Import always makes **new** bots with new ids; a clashing name becomes "Name 2". Nothing existing
  is changed. Files are checked (format, schema version, 50 MB cap, count caps); unknown fields
  are ignored and a broken file is refused with a clear message.

### Watching what bots do
- **Activity log** (Bots ▸ Activity Log…, ⇧⌘L): tools run, approvals, bot-to-bot messages and
  routines, capped and with secrets masked.
- **Pause a bot** from its chat header or the sidebar menu: no replies, tools or team messages
  until you resume it.

### Running in the background
- Closing the window keeps Meeple running in the **menu bar** (status, Open Meeple, Quit ⌘Q).
- **Notifications** (Settings, off by default) when a bot finishes or needs approval. Approval
  notifications have **Approve** and **Deny** buttons that answer only that exact card; a stale
  one does nothing. Notifications never include message text.
- **Launch at login** (Settings), for the built `Meeple.app`.
- Mac sleep stops replies in flight cleanly; overdue approval cards close without running.

### Connectors (MCP)
- In Settings: add an MCP server by URL (https, or http for localhost) with an optional token, or
  the GitHub preset. Choose which bots may use it. Read-only tools run directly; everything else
  gets an approval card. Results are treated as untrusted.

### API key and secrets
- Settings ▸ API key. Any OpenAI-compatible API works (xAI by default).
- The API key and connector tokens are kept in a private file, `secrets.json`, in Meeple's data
  folder, readable only by your Mac user. Meeple does not use the Keychain for them, so macOS
  doesn't ask for your password. Keys never go into settings, logs, errors or exports.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘N | New bot |
| ⌥⌘, | Edit bot |
| ⇧⌘M | Memory |
| ⇧⌘N | New group chat |
| ⌥⌘T | Show or hide team activity |
| ⇧⌘F | Search |
| ⇧⌘L | Activity log |
| ⇧⌘R | Routines |
| ⌘Return | Send (chat and group chat) |
| ⌃C | Expand or collapse bot-to-bot exchanges in a chat |
| ⌃⌥Space | Quick launcher (anywhere) |
| ⌘, | Settings |
| ⌘Q | Quit |

## Where things are saved

```
~/Library/Application Support/Meeple/   (or MEEPLE_DATA_DIR)
  settings.json            app settings (no keys)
  secrets.json             API key and connector tokens, private to your user
  bots/<id>/bot.json       name, job, color, icon, model, teammates, paused
  bots/<id>/chat.jsonl     that bot's messages
  bots/<id>/memory.json    memory notes
  bots/<id>/images/        pictures in that chat
  bots/<id>/files/         the bot's workspace
  groups.json, groups/     group chats
  team/messages.jsonl      bot-to-bot messages
  team/paused.json         bots paused by the loop check
  routines.json            routines
  activity.jsonl           activity log
  usage.json               today's usage for the budget
  connectors.json          connectors (no tokens)
  logs/connectors.log      one line per connector call (no arguments, no tokens)
```

## Build, run, test

Needs Xcode or its command line tools (Swift 5.9+).

```bash
swift build
swift test                        # no network, no key
./scripts/build-app.sh            # builds build/Meeple.app (ad-hoc signed, Sparkle inside)
open build/Meeple.app
```

For development: `MEEPLE_FAKE_PROVIDER=1` uses an offline echo bot, and `MEEPLE_DATA_DIR=/tmp/x`
keeps data in another folder.

Updates use Sparkle (App menu ▸ Check for Updates…), only when a feed URL is set at build time.
The app is ad-hoc signed and not notarized.

## Known limits

- Routines run only while Meeple is running and the Mac is awake; a missed run happens once, later.
- ⌃⌥Space may clash with another app's shortcut; if so, turn it off in Settings.
- Token counts for the budget are estimates.
- Connectors support Streamable HTTP MCP servers with tokens only (no OAuth, no local servers).
