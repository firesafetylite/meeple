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

./scripts/test.sh                 # 427 tests must be green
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

There were four branches (`main`, `redesign`, `remove-team-feed-and-role`, plus a `node/main` fetched from
a second repo) and it caused a real problem: the prompt-caching work was committed to a *different* repo
(`~/Developer/Meeple`) that the running app never built from, so a fix was reported as done while the
running app still had the bug.

Old tips are tagged so nothing was lost: `archive/main-old`, `archive/redesign-550b5bd`.

## The other repo

`~/Developer/Meeple` still exists and still holds three commits that are not in this one:
`a0580eb`, `956c3e1`, `2362f15` — the prompt-caching work. `git fetch` from it with
`refs/remotes/node/main` (already fetched here) and port those by hand when the caching fix is wanted in
the running app. A straight `git merge` conflicts in 18 files because the two trees diverged for 68
commits; the conflicts are mostly "this repo already has the newer version", so it is a careful port, not
a merge.
