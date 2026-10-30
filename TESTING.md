# Testing Meeple

Run everything:

```bash
cd ~/Developer/Meeple && ./scripts/test.sh
```

46 unit tests, all offline. No real API calls are made: streaming is tested with a mock
network layer (`MockURLProtocol`) and fake providers, and the API key uses an in-memory store.
Test data goes to a temporary folder that is removed after each test.

| File | Covers |
|---|---|
| `StorageTests` (11) | bot/chat/settings save and load, creation order, missing settings fields, no key in settings, delete removes only one bot's folder, unreadable chat file moved aside (never lost), junk folders skipped |
| `SSEParserTests` (9) | content deltas, `[DONE]`, comments/blank/role-only lines, CRLF, unicode, API error payloads, bad JSON, text split across chunks |
| `ProviderTests` (6) | streaming from a mock server, request URL/headers/body, stopping at `[DONE]`, HTTP errors (key never in message), no request without a key, bad server address, offline fake |
| `AppModelTests` (12) | create (trimming, validation, selection, saved), rename, edit and system prompt, delete and next selection, reload from disk, separate chats per bot, unread dot set and cleared, key goes to Keychain store only, settings |
| `ChatViewModelTests` (8) | send and stream into the reply, saved to disk, system prompt first with history, empty draft ignored, errors shown but not sent back, partial reply kept on error, Stop, no double send, history reloads |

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
6. Afterwards: `rm -rf /tmp/meeple-play`.

## Manual check with a real key

Open Settings (⌘,), paste the xAI key, Save, then chat. Check that the key appears in Keychain
Access under `app.meeple.Meeple` and not in any file under `~/Library/Application Support/Meeple`.
