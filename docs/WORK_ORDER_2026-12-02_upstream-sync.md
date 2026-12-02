# Work order — Maccy: merge upstream 2.8.0 into the custom fork (2026-12-02)

Reviewer: Claude (independent verifier). Implementer: Antigravity.
Baseline: `master@5826585` (v3.1.5-custom). Upstream `p0deje/Maccy` `master` (latest 2026-11-22).
Fork is 13 commits ahead, **4 behind** (custom diff: 85 files, +15,911/−498).
Note: Maccy is installed (3.1.5-custom) but was **not running** on the iMac at review time — confirm with the owner whether it should launch at login (ask once, in the report).

## Missing upstream commits
- `f0b571e` Give pins without a free key no shortcuts (#1611) — bug fix
- `7c1644b` Release 2.8.0, `f58b64a` Indonesian localization, `e24f997` README

## M1 — merge upstream/master (P2)
Branch `sync/upstream-2026-12`, `git merge upstream/master` (no rebase). Keep all custom features: snippet expansion (CGEventTap, dt/sdt, yyyyMMdd), snippet encryption, JSON backup, cross-Mac cloud sync, HIG UI, GitHub auto-updater. Run the existing test target + build Universal Binary.
- Accept: tests green; pins beyond available keys show no shortcut and no crash; snippets still expand mid-word correctly; encrypted snippets still decrypt after upgrade; clipboard history and search work.

## M2 — release
Bump `3.1.6-custom`, install on iMac. No GitHub release unless asked.

## Git
`origin` = GitHub `hungmtuci/Maccy`; push `master` to `origin`, never to `upstream`. No force-push. Create/update `docs/SESSION_HANDOFF.md`.
