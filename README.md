# ☕ Kofein

A tiny macOS menu bar app that keeps your Mac awake.
No Amphetamine, no `caffeinate` — just native IOKit power assertions, an optional closed-lid mode,
and built-in updates from GitHub Releases. English, Czech and Slovak UI (follows the system language or pick one in Settings).

<p align="center"><img src="Resources/icon_256.png" width="128" alt="Kofein icon"></p>

## Features

- **Keep awake** indefinitely, for 15 min / 1 / 2 / 4 / 8 hours, a custom duration or **until a clock time**
  (e.g. 17:30), with an optional compact countdown in the menu bar and a notification 5 minutes before the end.
- **Global shortcut ⌃⌥⌘K** to toggle (no Accessibility permission needed).
- **Automation:** start when the power adapter is connected, stop on battery, stop when the screen locks.
- **Scriptable:** `kofein://` URL scheme and a `kofein` command-line tool (see below).
- **Modes:** keep the system awake (on AC power), keep the display on, keep the disk awake.
- **Closed-lid mode:** keep running with the lid closed, even on battery (`pmset disablesleep 1`).
  It is always reverted when Kofein quits, and switches itself off on low battery (< 20 %), overheating,
  Low Power Mode on battery or after an optional time limit. If sleep was left disabled (crash, force quit),
  Kofein offers to restore it on the next launch. Ending it with the lid already shut puts the Mac to sleep.
- **Crash-safe:** power assertions are owned by the Kofein process, so the kernel releases them
  automatically if the app quits or crashes. Nothing is ever left behind.
- **Signed updates:** *Check for Updates…* downloads the latest GitHub Release, verifies its **Ed25519
  signature**, refuses older builds, requires Gatekeeper (notarization) approval and restarts.
  Optional automatic check once a day.
- **Settings window** (⌘, or `kofein://settings`), optional left-click toggle (right-click opens the menu).
- Open at Login, activate on launch, About panel with version, build number, build date and commit.

## Automation

URL scheme (works from Shortcuts, Raycast, Alfred, scripts — `open -g` keeps it in the background):

```bash
open -g "kofein://activate"                 # indefinitely
open -g "kofein://activate?minutes=45"      # also ?hours=2, ?seconds=…
open -g "kofein://activate?until=17:30"
open -g "kofein://deactivate"
open -g "kofein://toggle"
open -g "kofein://lid-off"                  # turn closed-lid mode off (turning it on needs the menu)
```

Command-line tool (bundled in the app):

```bash
sudo ln -sf /Applications/Kofein.app/Contents/Resources/kofein /usr/local/bin/kofein
kofein on            # indefinitely        kofein on 30 | 2h | 90m | until 17:30
kofein off           kofein toggle         kofein status [--json]
```

## Requirements

- macOS 13 Ventura or newer, Apple silicon (arm64)
- Xcode Command Line Tools to build (`xcode-select --install`)

## Install

### Homebrew

```bash
brew install --cask jankryh/tap/kofein
```

Installs the app and the `kofein` command-line tool. Kofein updates itself; `brew upgrade` works too.

### From a release

1. Download `Kofein-<version>.zip` from [Releases](../../releases) and unzip it.
2. Move `Kofein.app` to `/Applications` and open it.

Releases are signed with a Developer ID and notarized by Apple, so Gatekeeper opens them normally.
(If you build it yourself without a Developer ID, the app is ad-hoc signed and the first launch needs
**right-click → Open**, or `xattr -dr com.apple.quarantine /Applications/Kofein.app`.)

### From source

```bash
git clone https://github.com/jankryh/kofein.git
cd kofein
./build.sh                                   # -> build/Kofein.app
cp -R build/Kofein.app /Applications/
open /Applications/Kofein.app
```

## Closed-lid mode without a password prompt

Changing `pmset disablesleep` requires root, so by default macOS asks for an admin password
every time you toggle closed-lid mode. To skip the prompt, install a narrow sudoers rule **once**:

```bash
sudo ./install-sudoers.sh
```

This creates `/etc/sudoers.d/kofein`, which allows **only** these two commands for your user,
without a password:

```
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

The rule is validated with `visudo` before it is installed. Kofein calls `sudo -n` (never prompts);
if the rule is missing it falls back to the standard macOS admin dialog.

To remove it:

```bash
sudo rm /etc/sudoers.d/kofein
```

> **Managed Macs:** if your Mac is managed by an MDM (Jamf, Intune, …), IT policies may remove
> files from `/etc/sudoers.d`. Kofein then simply falls back to the password prompt.

## Versioning and releases

- `VERSION` holds the marketing version (e.g. `1.2.0`); bump it manually.
- `BUILD_NUMBER` auto-increments on every `./build.sh`.
- Build date, git commit and the update repo (`KOFEIN_REPO`, default `jankryh/kofein`) are written
  into `Info.plist` and shown in **About Kofein**.

To publish a release that the built-in updater picks up:

```bash
echo 1.3.0 > VERSION && git commit -am "Bump version to 1.3.0"
./release.sh "Short release notes"
```

`release.sh` builds the app, signs it with your **Developer ID** (auto-detected from the keychain,
or `SIGN_IDENTITY="Developer ID Application: …"`), **notarizes and staples** it, tags `v<VERSION>`,
uploads `Kofein-<VERSION>.zip` to GitHub Releases and pushes the tag.

Release notes come from the matching `## [x.y.z]` section of `CHANGELOG.md` (or the first argument).
`release.sh` also publishes the SHA-256 and bumps the Homebrew cask in `~/Projects/homebrew-tap`.

### Update signing key: back it up

The Ed25519 key that signs updates lives in the login keychain (`kofein-update-ed25519`). If it is lost,
existing installs can no longer be updated automatically. Keep an **encrypted backup** (no password
manager needed; the file is useless without the passphrase):

```bash
swift Tools/sign_update.swift --export ~/Library/CloudStorage/Dropbox/Privat/kofein-update-key.enc   # asks for a passphrase
swift Tools/sign_update.swift --import ~/Library/CloudStorage/Dropbox/Privat/kofein-update-key.enc   # restore on a new Mac
```

## Development

```bash
swift test      # unit tests of Sources/KofeinCore (versions, time parsing, signatures, closed-lid guards)
./build.sh      # build the app
```

CI (GitHub Actions) runs the tests and an ad-hoc signed build on every push.

One-time notarization setup, either an **App Store Connect API key** (preferred: survives MDM Keychain wipes)
in `~/.appstoreconnect/notary.env`:

```bash
ASC_KEY_PATH=~/.appstoreconnect/AuthKey_XXXXXXXXXX.p8
ASC_KEY_ID=XXXXXXXXXX
ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
```

or a Keychain profile (app-specific password from appleid.apple.com):

```bash
xcrun notarytool store-credentials kofein-notary \
  --apple-id you@example.com --team-id ABCDE12345
```

App icon: `Resources/icon_1024.png` is the source (824 px tile on a transparent 1024 px canvas, macOS grid).
After changing it, rebuild `Kofein.icns` and the README image:

```bash
I=$(mktemp -d)/Kofein.iconset && mkdir -p "$I"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon_1024.png --out "$I/icon_${s}x${s}.png"
  sips -z $((s*2)) $((s*2)) Resources/icon_1024.png --out "$I/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$I" -o Resources/Kofein.icns
sips -z 256 256 Resources/icon_1024.png --out Resources/icon_256.png
```

Every release also carries `Kofein-<VERSION>.zip.sig`, an **Ed25519 signature** made with a key that
lives only in the maintainer's keychain (`swift Tools/sign_update.swift --generate`, once; `release.sh`
signs automatically). The public key ships in the app (`Resources/update_public_key.txt`).

The updater refuses to install unless: the Ed25519 signature is valid, the downloaded build is newer than
the installed one, the bundle identifier and code signature match, the Team ID is the same (Developer ID
builds) and Gatekeeper accepts it (notarized; the quarantine flag is kept). It verifies inside a private
temp directory, swaps the app in place, re-checks the signature and rolls back on failure.
So a compromised GitHub account alone cannot push a malicious update.

## Project layout

```
Sources/main.swift            the app (AppKit, IOKit, ServiceManagement)
Sources/KofeinCore/           pure logic, unit-tested (Tests/KofeinCoreTests, Package.swift)
CHANGELOG.md                  release notes (Keep a Changelog)
Resources/{en,cs,sk}.lproj    localized strings
Resources/icon_1024.png       app icon source; Kofein.icns is built from it (see Development)
Resources/update_public_key.txt  Ed25519 public key for update verification
Tools/sign_update.swift       generate key / sign / verify update archives
Tools/kofein                  command-line tool (bundled in the app)
build.sh                      build + sign (Developer ID if available, else ad-hoc)
release.sh                    build + notarize + zip + GitHub Release
install-sudoers.sh            optional passwordless closed-lid mode
```

## License

MIT — see [LICENSE](LICENSE).
