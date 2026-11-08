# Meeple on Linux

This directory is the start of the Linux port. Read this before assuming anything works.

## What is here

| File | What it is |
|---|---|
| `Package.swift.linux` | A Linux-only manifest. The main `Package.swift` declares macOS 14 and depends on Sparkle, so it cannot be used here at all. |
| `Dockerfile` | Builds and runs the core's tests on Linux. |

## What actually works on Linux today

**The core logic, as a library.** `Sources/MeepleCore` — 10,433 lines covering providers, streaming,
the tool loop, storage, group chats, the team router, memory, compaction and slash commands, with 468 tests.

It was made portable by three changes, each behind a seam:

- **Security** — `KeychainSecretStore` is now `#if canImport(Security)`; the real store was always
  `FileSecretStore`, which is plain Foundation.
- **ImageIO / UniformTypeIdentifiers** — image shrinking is an `ImageShrinker` protocol. Linux gets a
  passthrough; a real decoder plugs in without touching anything else.
- **Combine** — one pipeline existed (an `objectWillChange` sink feeding the activity summary). Replaced
  with a callback.

`PortabilityTests` enforces all three, so an unguarded Apple import fails the suite.

## What does NOT work on Linux today

**There is no user interface.** Nothing in `Sources/Meeple` or `Sources/MeepleUI` builds here — 28 of those
30 files import SwiftUI or AppKit. There is no `main()`, no window, no chat view. The core is a library.

**`ObservableObject` and `@Published` remain in 9 core files.** Those are not Foundation; they come from
SwiftUI-era API. A Linux toolchain needs them provided — check `swift build` output below, because this has
not been verified.

## How to find out what actually happens

```sh
docker build -f linux/Dockerfile -t meeple-linux .
docker run --rm meeple-linux
```

A passing run means the core is genuinely portable. A failing run tells you exactly which file to fix, and
that output is worth more than any claim in this document.

**This has not been run.** It was written on a Mac with no Docker, so treat the first build as the real
answer to "does the core run on Linux", not as a formality.

## Next steps, in order

1. **Get the core building and testing on Linux.** Fix whatever the first run shows. This is the whole
   foundation; don't start the UI before it is green.
2. **Choose the UI toolkit.** The intended route is [Adwaita for Swift](https://github.com/AparokshaUI/adwaita-swift),
   which gives a SwiftUI-shaped declarative API over GTK4/libadwaita — so the port is Swift reimplementing
   views, not a second language. It needs `libgtk-4-dev` and `libadwaita-1-dev`.
   The alternative is a web UI (Tauri) against the core over IPC; the abandoned start of that is in
   `~/Developer/meeple-rs`.
3. **Port one screen.** `Sources/Meeple/ChatView.swift` (862 lines) is the honest test: a scrolling
   transcript, a composer, approval cards inline, tool rows. If that translates, the rest will.
4. **The rest**, in rough order of value: sidebar, bot settings, settings, group chat, connectors.

## Things worth knowing before you start

- **`MainActor` is used heavily** in the core. It works on Linux, but expect to think about it.
- **The MCP SDK** is pure Swift and should build; if it doesn't, that's the first thing to report.
- **`WorkspaceTools`** spawns `/bin/zsh`. On Linux that should be `/bin/sh` or a configured shell — one line,
  but the sandboxing assumptions around it are macOS-flavoured and worth reviewing.
- **Sparkle** (auto-update) has no equivalent here and is simply absent. A Flatpak or distro package
  handles updates instead.
- **`NOTES-FOR-PORTER.md`** in the app's data folder has the original porting notes, including why prompt
  caching must not be casually rewritten. It predates the portability work above, so parts are now stale,
  but the caching and approval sections are still accurate and still matter.
