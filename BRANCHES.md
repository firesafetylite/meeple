# Branches

Two branches, and they mean something specific.

- **`dev`** — where work happens. Commit here freely, including half-finished things. This is the branch
  you build and run while trying an idea out.
- **`main`** — what the user's Mac runs. Only fast-forward it from `dev` when a change is finished, built
  and tested.

Both point at the same commit right now, which is correct: everything on `dev` is currently done.

## Promoting `dev` to `main`

```sh
cd ~/Developer/Meeple-redesign

./scripts/test.sh                 # 432 tests must be green
./scripts/build-app.sh            # and it must build as an app

git checkout main
git merge --ff-only dev           # never a merge commit; refuses if main moved
git checkout dev
```

`--ff-only` is deliberate. It fails rather than creating a merge commit, so `main` can only ever be a
commit that was actually tested on `dev`.

## Why not just work on `main`

Because the app the user runs is built from it. A half-finished experiment on `main` means the copy on
their Mac is broken or misleading, and there is no signal that it is.

## What happened before this

There were four branches (`main`, `redesign`, `remove-team-feed-and-role`, plus a `node/main` fetched from a
second repo), and it caused a real problem: the prompt-caching work went into a *different* repo
(`~/Developer/Meeple`) that the running app was never built from, so a fix was reported as done while the app
in use still had the bug. That is the whole reason `main` exists now, and why it is only ever fast-forwarded.

Old branch tips are tagged: `archive/main-old`, `archive/redesign-550b5bd`.

## The other repo: gone, merged in

There used to be a second repo, `~/Developer/Meeple`, holding a parallel "node" track that diverged for 68
commits. Its only unique work was three prompt-caching commits. Those were ported by hand onto `dev` in
`1f5a233` (a straight merge conflicted in 18 files, mostly where this repo already had the newer code), and
the repo was then deleted once every one of its 24 commits was confirmed present here.

The three ported changes, so they can be recognised later:

- `x-grok-conv-id` (xAI) and `prompt_cache_key` (OpenAI/Azure) for cache steering, plus
  `stream_options.include_usage` with a retry when a server rejects it
- reading `cached_tokens` (OpenAI/xAI) and `prompt_cache_hit_tokens` (DeepSeek) into `DailyUsage`
- pinning the system prompt head behind a fingerprint so the cached prefix survives between turns

Measured against the live provider after the port: 4,608 of 4,859 tokens cached, 94.8%.

A safety copy of the deleted repo's history is at `~/Developer/meeple-node-archive.bundle`. Nothing needs
it; delete it whenever.
