# Testing Meeple

Run everything:

```bash
cd ~/Developer/Meeple && ./scripts/test.sh
```

90 unit tests, all offline. No real API calls are made: streaming is tested with a mock
network layer (`MockURLProtocol`) and fake providers, and the API key uses an in-memory store.
Test data goes to a temporary folder that is removed after each test.

| File | Covers |
|---|---|
| `StorageTests` (11) | bot/chat/settings save and load, creation order, missing settings fields, no key in settings, delete removes only one bot's folder, unreadable chat file moved aside (never lost), junk folders skipped |
| `SSEParserTests` (10) | content deltas, tool-call deltas, `[DONE]`, comments/blank/role-only lines, CRLF, unicode, API error payloads, bad JSON, text split across chunks |
| `ProviderTests` (10) | streaming from a mock server, tool-call pieces assembled across chunks, `tools` / `tool_calls` / `tool_call_id` in the request body (and no `tools` key when there are none), offline fake's tool demo, request URL/headers/body, stopping at `[DONE]`, HTTP errors (key never in message), no request without a key, bad server address, offline fake |
| `AppModelTests` (12) | create (trimming, validation, selection, saved), rename, edit and system prompt, delete and next selection, reload from disk, separate chats per bot, unread dot set and cleared, key goes to Keychain store only, settings |
| `ChatViewModelTests` (8) | send and stream into the reply, saved to disk, system prompt first with history, empty draft ignored, errors shown but not sent back, partial reply kept on error, Stop, no double send, history reloads |
| `MemoryTests` (10) | notes saved in the bot's own folder and reloaded, per bot, validation and dedupe, edit and delete, match by short id or text, unreadable memory moved aside, prompt lists notes with ids and keeps the newest within the budget, chat prompt includes memory, delete bot removes memory |
| `JSONLStorageTests` (9) | append and last-line-wins, full rewrite, cut-off last line set aside and rest kept, append after a missing newline, compaction, **migration of an old `chat.json`** (old file kept as `.migrated`), existing `.jsonl` left alone, chat appends instead of rewriting, clear |
| `ToolLoopTests` (8) | tools offered to the model, safe tool runs and result goes back, forget, several rounds and several calls per round, **round cap** (and no dangling calls afterwards), unknown tool and bad arguments, current time, `write_note_file` stays inside the bot's folder |
| `ApprovalTests` (8) | **approve** runs once, **deny** doesn't run and the model is told, **timeout** doesn't run (late click ignored), model text or arguments can't approve, wrong id and double answers ignored, Stop while waiting, waiting card from a previous run expires on load, `write_note_file` never writes without approval |
| `PauseAllTests` (4) | stops every stream, refuses sends until Resume (including chats opened while paused), closes a waiting card without running it, blocks safe tools in the same round |

## Manual check (no key needed)

```bash
./scripts/build-app.sh
MEEPLE_FAKE_PROVIDER=1 MEEPLE_DATA_DIR=/tmp/meeple-play build/Meeple.app/Contents/MacOS/Meeple
```

1. Make two bots with ⌘N. Each gets its own color and icon.
2. Send a message to bot A; the offline echo streams in.
3. Send again and quickly switch to bot B; bot A gets an unread dot that clears when you go back.
4. Right-click to rename, edit, and delete (a confirmation appears first).
5. Quit and reopen with the same command; bots, chats and the selected bot come back.
6. Type `remember I like tea`; the note appears under Memory (chat header). Edit and delete it there.
7. Type `write file hello`; an approval card appears. Deny it (nothing is written), then try again
   and Approve: `/tmp/meeple-play/bots/<id>/files/demo.txt` appears. Leave one waiting for 2 minutes to see it time out.
8. Start a reply, then press Pause All: everything stops, the composer is disabled, and a banner offers Resume All.
9. Afterwards: `rm -rf /tmp/meeple-play`.

## Manual check with a real key

Open Settings (⌘,), paste the xAI key, Save, then chat. Check that the key appears in Keychain
Access under `app.meeple.Meeple` and not in any file under `~/Library/Application Support/Meeple`.
