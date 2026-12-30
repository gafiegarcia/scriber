# Scriber

A native macOS dictation app in Swift, SwiftUI and AppKit, built at the repository root. The user runs it every day, so a broken install costs them real work.

## Where things are written down

- `docs/PRODUCT_SPEC.md`: how Scriber must behave. Read it before changing behaviour.
- `docs/PASTE_ENGINE.md`: how text reaches other apps.
- `docs/BUILDING.md`: building and installing. `docs/RELEASING.md` and `docs/VERSIONING.md` cover publishing.
- `docs/AUTOMATED_CHECKS.md`: what each script in `scripts/` proves, and how to read the running app. `docs/MANUAL_CHECKS.md` holds the checks only the user can run.
- `docs/ROADMAP.md`: committed work, one line per item under `## Upcoming` or `## Long-term`, each linking its Notion task.
- `CHANGELOG.md`: user-visible changes, under `Unreleased` until a version is tagged.

Each fact lives in one of these. Docs describe the present; the history goes in commit messages. Cite code by symbol and file, as in `` `discardExpiredDictations` (`DictationHistoryMaintenance.swift`) ``, never by line number; `./scripts/check-docs.sh` checks citations.

Skills in `.agents/skills/` are gitignored on purpose.

## Checking a change

- Run `./scripts/check.sh` after changing Swift. Also run `./scripts/smoke.sh` when startup, the pill or an `NSViewRepresentable` changed; it catches main-thread wedges no test does.
- A successful build says nothing about what the app shows. Read UI claims from the running app (`AUTOMATED_CHECKS.md` covers the cheap ways), and say what a check would have shown if it had failed.
- For something that flickers or happens too fast to describe, ask the user for a screen recording and read it frame by frame.
- There is no UI test suite, and adding one needs a regression a package test can't catch.
- Anything that calls ElevenLabs or spends API credit needs the user's OK. The API key lives only in Scriber's Keychain item.

## Shipping

- Install a verified change rather than leaving it in a build folder: bump the build, build Release, run `./scripts/inspect-release.sh`, and install per `docs/BUILDING.md`.
- Several sessions work in this repository at once. Before bumping the build in a worktree, run `git log --oneline HEAD..main`; if it prints anything, rebase onto `main` and bump past its number, or the install silently drops whatever landed there.
- Commits follow Conventional Commits with Angular's types; scope only a commit confined to one subsystem, such as `fix(paste):`. Merge into `main` fast-forward only and locally, and tag on `main` after the merge.
- Don't push or publish unless the user asks.

## Code comments

Default to no comment; let clear naming and small functions carry the *what*. Write a comment (both `//` and `///`) only for a non-obvious *why*: an undocumented macOS, SwiftUI, AppKit, or API quirk; a measured constant; or a trap that looks tempting to "simplify" away. Keep it to 1–2 concise lines — no bug-history essays (those belong in commit messages) and no prose walls on `private` symbols. When touching an existing file, trim bloated legacy comments down to the real invariants.
