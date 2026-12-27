# Changelog

All notable changes to Kofein are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
versioning: [SemVer](https://semver.org/). The in-app updater shows the GitHub Release notes for each version.

## [Unreleased]

## [1.6.3] - 2026-12-27

### Changed
- New app icon: a white espresso cup with power-symbol latte art on an orange tile.

## [1.6.2] - 2026-12-10

### Added
- Slovak localization (Slovenčina) — selectable in Settings → Language or follows macOS.

## [1.6.1] - 2026-12-10

### Added
- Language setting (Same as macOS / English / Čeština), switches live without a restart.

### Changed
- Leaner menu: start/stop, durations, keep-awake modes, closed-lid mode, Check for Updates…, Settings, About, Quit.
  Automation, shortcut, countdown, notifications, launch options, auto-update and the closed-lid time limit
  moved to Settings.

### Fixed
- Unit tests are time-zone independent (CI runs in UTC).

## [1.6.0] - 2026-12-10

### Added
- Settings window (⌘,) with all options in one place; optional left-click toggle (right-click / ⌥-click opens the menu).
- Unit tests for the core logic (`swift test`) and GitHub Actions CI (tests + build on every push).
- Encrypted backup / restore of the update signing key (`Tools/sign_update.swift --export / --import`).
- Homebrew tap: `brew install --cask jankryh/tap/kofein` (installs the `kofein` CLI too).
- `kofein://settings` opens the Settings window.

### Changed
- Pure logic (versions, time parsing, signatures, closed-lid guards) moved to `Sources/KofeinCore`.
- `release.sh` takes release notes from CHANGELOG.md, publishes the SHA-256 and bumps the Homebrew cask.

## [1.5.0] - 2026-12-10

### Added
- Until a clock time (e.g. 17:30) and custom durations.
- Global shortcut ⌃⌥⌘K to toggle (no Accessibility permission needed).
- Automation: start on power adapter, stop on battery, stop when the screen locks.
- `kofein://` URL scheme (`activate?minutes=|hours=|until=`, `deactivate`, `toggle`, `lid-off`).
- `kofein` command-line tool bundled in the app (`on 30 | until 17:30 | off | toggle | status [--json]`).
- Notification 5 minutes before a timed session ends; closed-lid safety cut-offs notify too.

### Changed
- Correct plurals in Czech and English; VoiceOver describes the current state; optional menu-bar countdown.

## [1.4.0] - 2026-12-10

### Security
- Updates are verified with an Ed25519 signature (`.zip.sig`); unsigned, tampered or older builds are refused.
- Updater keeps the quarantine flag and requires Gatekeeper approval (notarization); signature re-checked after install, with rollback.

### Added
- Closed-lid mode turns itself off on low battery (< 20 %), overheating, Low Power Mode on battery, or after an optional time limit.
- Detects sleep left disabled after a crash and offers to restore it.
- Puts the Mac to sleep when closed-lid mode ends with the lid already shut.

### Changed
- Power state is read from IORegistry instead of parsing `pmset` output; every toggle is verified.
- Timed sessions use kernel-side assertion timeouts.

## [1.3.0] - 2026-12-10

### Added
- Developer ID signing and notarization, `release.sh`, About window with version/build/commit, Czech + English UI,
  Check for Updates from GitHub Releases, passwordless closed-lid mode via `install-sudoers.sh`, app icon.

[Unreleased]: https://github.com/jankryh/kofein/compare/v1.6.2...HEAD
[1.6.2]: https://github.com/jankryh/kofein/compare/v1.6.1...v1.6.2
[1.6.1]: https://github.com/jankryh/kofein/compare/v1.6.0...v1.6.1
[1.6.0]: https://github.com/jankryh/kofein/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/jankryh/kofein/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/jankryh/kofein/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/jankryh/kofein/releases/tag/v1.3.0
