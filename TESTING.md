# Testing Meeple

Run everything:

```bash
cd ~/Developer/Meeple && ./scripts/test.sh
```

146 unit tests, all offline. No real API calls are made: streaming is tested with a mock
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
| `TeamRouterTests` (16) | **routing and the one-reply flow** (hand-off line, receiver gets one labelled message, sender gets one wrapped reply), untrusted wrapping and tag neutralizing, tool offered only with teammates, **disallowed**, unknown and self targets, **Pause All** blocks the router, **hop limit** (and the notice in the origin chat), hop counting along a chain, reply-back refusal (no deadlock), **rate limit** per hour, **loop check** pauses both bots until resume, **daily budget** in router and chat, **persistence** of the log, old files still load, unique names, **feed grouping** by task, offline `ask` demo |
| `ConnectorTests` (23) | against a **local fake MCP server** (`FakeMCPServer`, 127.0.0.1, random port) through the real SDK: **connect, list tools, call** (bearer header sent), tool errors; **read-only vs risky** rules (write words, camelCase, missing/false/destructive hints → risky); **per-bot permission** and on/off (tools hidden, calls refused, nothing reaches the server) in the manager and in AppModel; **token never in `connectors.json`, the log, any file under the data folder, errors or `lastError`**, and an echoed token is hidden; Remove deletes only its own Keychain item; URL rules and the GitHub preset (stored, never contacted); **HTTP 401/503 failures**, unreachable server, **timeouts** for slow calls and slow listing; result wrapping, tag neutralizing and truncation; dotted names ↔ `__` wire names, including streamed tool calls; **approval flow** (risky and unannotated tools wait for the card; approve runs once, deny never runs; read-only runs with no card and the model sees an untrusted block); refused for a bot that isn't allowed; **Pause All** blocks calls and refresh, closes a waiting connector card (late click ignored), and abandons a slow call in flight within a second |
| `BackgroundTests` (13) | **window closed**: reply and tool loop finish after presence goes inactive, selected bot gets an unread dot that clears on reopen, menu bar activity counts (working, waiting, paused); **notifications**: off by default (old settings files too) and no permission asked, permission asked once on enable, posts only when Meeple isn't in front, no message text, refusal or no notifier keeps it off; **no approval from a notification** (clicking only selects the bot; the card stays pending until clicked in the app); **loop pause saved** across restarts until Resume / Resume All, dropped on bot delete; **sleep/wake (simulated)**: streaming stops with a visible message, no requests while asleep, works again after wake; a teammate task fails cleanly; approval cards keep their deadline and overdue ones expire on wake without running; **launch at login** controller with a fake (unavailable/notFound disabled, enable/disable, needs approval, errors, refresh); **core has no UI imports** |
| `TeamApprovalTests` (4) | **approval isolation**: a risky tool asked for by the receiver shows a card only in the receiver's chat; the sender's text and the sender's `approve` can't run it, only a click in the receiver's chat can; deny; Pause All while waiting; a bot message is never sent to the model as a plain user message |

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
9. Make bots `A` and `B`. Edit A, tick B under Allowed teammates. In A type `ask B: summarize my week`:
   A shows a hand-off line, B shows "From bot A — not from you", A gets B's reply.
   The hand-off also shows in the Team Activity panel (⌥⌘T).
10. In Settings ▸ Team and daily budget, set hops per task to 0 and Save Limits; ask again and A's chat
    says the hop limit was hit. Set the daily request limit to 1 to see the budget message. Restore defaults.
11. Remove B from A's teammates; `ask B: …` now just echoes (the tool isn't offered).
12. Bots ▸ Connectors… (⇧⌘K) ▸ Add ▸ Custom: name `local`, URL `http://127.0.0.1:9/mcp`, tick bot A.
    Nothing listens there, so the row shows an error and no tools; `http://example.com` is refused (https only).
    Toggle it off/on, untick A, Remove. (Don't add the GitHub preset with a real token unless you mean to use it.)
13. The app menu has Check for Updates…; it's greyed out when the build has no `.feed-url.txt`.
14. Close the window (red button): Meeple stays running; the menu bar item shows status. Start a
    reply in a bot first and close the window: reopen from the menu bar (Open Meeple) and the reply is
    there with an unread dot on other bots. Pause All / Resume All work from the menu bar; Quit quits.
15. Settings ▸ When the window is closed: turn notifications on (macOS asks once). Send a message,
    switch to another app: a "Finished a reply." notification appears. `write file x` with Meeple in
    the background shows "waiting for your approval"; clicking the notification only opens the bot,
    the card still needs a click. Turn notifications off again.
16. Launch at login: only try it with a copy in /Applications if you really want it (it changes your
    login items); turn it off again afterwards. Under `swift run` the toggle is disabled.
17. Sleep: start a long reply (fake provider), choose Apple menu ▸ Sleep, wake: the reply shows
    "Your Mac went to sleep…" and new messages work.
18. Afterwards: `rm -rf /tmp/meeple-play`.

## Manual check with a real key

Open Settings (⌘,), paste the xAI key, Save, then chat. Check that the key appears in Keychain
Access under `app.meeple.Meeple` and not in any file under `~/Library/Application Support/Meeple`.
