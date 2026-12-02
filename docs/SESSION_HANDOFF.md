# Maccy (Custom Fork) — Session Handoff

- **Updated:** 2026-12-02 14:30 +07:00
- **Machine:** iMac (`hunglx`, macOS 27.2.1 build 26B131, arm64, Swift 6.4.2 CLT + `MacOSX26.5.sdk`)
- **Branch:** `master` (pushed to `origin` = `git@github.com:hungmtuci/Maccy.git`; `upstream` = `https://github.com/p0deje/Maccy.git`, never pushed)
- **Installed App:** `/Applications/Maccy.app` v`3.1.6-custom` (Build `315`, Universal Binary `x86_64 arm64`, bundle ID `org.p0deje.Maccy`, ad-hoc signed, live PID `37370`)

## Completed Work (`docs/WORK_ORDER_2026-12-02_upstream-sync.md`)

### M1 — Upstream Sync (`7c7cc41`)
- Merged 4 commits from `upstream/master` (`e24f997`: `#1611` give pins without a free key no shortcuts, Release `2.8.0`, Indonesian localization, Simplified Chinese README) via `git merge` (no rebase) with zero merge conflicts, preserving every custom feature:
  - Snippets / `TextExpansionEngine` (`CGEventTap`, mid-word boundary guard `dt`/`sdt`, `yyyyMMdd` & `DD/YYYY` normalization)
  - Snippet AES-256-GCM encryption & JSON backup fidelity
  - Cross-Mac Google Drive Cloud Sync (`CloudSyncManager`, `SnippetStore`)
  - macOS HIG UI & 1-click GitHub auto-updater (`SoftwareUpdater`)
- Added `MaccyTests` Swift Testing target to `Package.swift`, added `#if DEBUG` detection of `swiftpm-testing-helper` in `AppDelegate.isTesting` & `History.isRunningUnitTests` (so `swift test` always runs strictly in-memory without touching disk SQLite or CloudSync), added `import AppKit` to `ShortenedTests.swift`, `#if SWIFT_PACKAGE` guards in `HistoryTests.swift` / `HistoryItemTests.swift`, and `MaccyTests/CustomForkRegressionTests.swift`.
- **Tests:**
  - Targeted regression suite (`CustomForkRegressionTests`, `noShortcutsForPinWithoutKey`, `pinningAfterAllShortcutsAreAssigned`, `SearchTests`, `ShortenedTests`, `SorterTests`): **24/24 passed** (`0.344s`).
  - Full upstream Swift Testing suite via CLT (`swift test --enable-swift-testing --disable-xctest`): **91/95 passed** (4 failures unrelated to merge: SwiftPM headless bundle lacks `StatusBarMenuImage` asset; headless Vision OCR returned empty string; 2 `HistoryTests` expectations differ due to pre-existing custom fork `isSynced` clear-protection & `title` handling).
- **Build:** Universal Binary (`arm64` + `x86_64`) via `./build_maccy.sh` (`MacOSX26.5.sdk`), 0 Swift errors / 0 Swift warnings, strict codesign verified.

### M2 — Release & Deploy (`3.1.6-custom`, Build `315`)
- Bumped `build_maccy.sh` (`3.1.5-custom (314)` → `3.1.6-custom (315)`) and `Maccy/SoftwareUpdater.swift` fallback version string.
- Built Universal Binary (`x86_64 arm64`) via `./build_maccy.sh --install`, installed to `/Applications/Maccy.app`, removed stray `~/dev/Maccy.app`.
- **Measurements (on-machine):**
  - Baseline v3.1.5-custom (PID `99349`, 3h uptime): `75 MB` footprint (peak `87 MB`), `#PORTS 354`, `#TH 4`, `0.0%` CPU.
  - Upgraded v3.1.6-custom (PID `37370`, 60s idle): **`0.083%` CPU** (`0.050s / 60.01s`), **`41 MB` footprint** (peak `50 MB`), `#PORTS 345`, `#TH 4`.
- **Live checks:** Clipboard capture verified live (`pbcopy` sentinel captured into `Storage.sqlite` within 1.5s); local & Drive snippet stores intact (`268` items, `36` collections); BTM login item currently `[enabled, allowed, notified]` for `/Applications/Maccy.app`.

## Pending Owner Action
- Ad-hoc code signing changed CDHash on rebuild → toggle **Privacy & Security → Accessibility** OFF → ON for **Maccy** (for `TextExpansionEngine` CGEventTap snippet expansion & auto-paste).
- Confirm whether **Maccy** should stay enabled for **Launch at Login** on this iMac (currently enabled in BTM).
