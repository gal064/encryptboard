# Encryptboard

A lightweight macOS clipboard manager in the spirit of [Maccy](https://maccy.app), with one
difference: **your clipboard history is encrypted, so no other program on your Mac can read
it**. Not malware you downloaded by mistake, not an AI agent with shell access, not a script.
That means you can keep passwords in your history instead of telling the clipboard manager to
ignore them.

Native Swift + AppKit. About 16 MB of memory, no CPU when idle, no animations, no network.

## Features

- **⇧⌘C** opens it. Start typing to search, Return pastes into the app you were using.
- Keeps the last 200 items, including images (with thumbnails and a full preview) and files.
- Pasting an item moves it to the top. Pinned items stay at the bottom, always visible.
- Rows are one line; the full item appears beside the list when you rest on a row.
- Items copied from password managers are saved but shown as `••••••••`, never previewed, and
  cleared from the clipboard a second after you paste them.
- History is encrypted with a key held by your Mac's Secure Enclave and unlocked with Touch ID.

## Install

Requires macOS 14 or later on a Mac with a Secure Enclave (Apple silicon, or Intel with a T2 chip).

### From the latest release

Paste this into Terminal:

```sh
curl -fL https://github.com/gal064/encryptboard/releases/latest/download/Encryptboard.zip -o /tmp/Encryptboard.zip
ditto -x -k /tmp/Encryptboard.zip /Applications
open /Applications/Encryptboard.app
```

**Why Terminal?** Encryptboard is ad-hoc signed, not signed with a paid Apple Developer ID
(on purpose, see below). Files downloaded with `curl` open normally. If you download the zip
in a browser instead, macOS will say it "cannot verify" the app. Either remove the quarantine
flag:

```sh
xattr -dr com.apple.quarantine /Applications/Encryptboard.app
```

or open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

To update, quit Encryptboard, run `rm -rf /Applications/Encryptboard.app`, then the same three
commands. Your history is kept.

Each release lists the zip's SHA-256 (`Encryptboard.zip.sha256`) if you want to check it.

### From source

Requires Xcode and XcodeGen (`brew install xcodegen`).

```sh
git clone https://github.com/gal064/encryptboard.git
cd encryptboard
scripts/install.sh   # builds, installs /Applications/Encryptboard.app and opens it
```

### First launch

1. macOS asks whether Encryptboard may use **"Encryptboard key"** in your keychain: click
   **Always Allow**.
2. Copy a few things, press **⇧⌘C**, and unlock with Touch ID.
3. The first time you paste, allow Encryptboard under **Accessibility** (needed to paste into
   other apps, as with Maccy).

Quit other clipboard managers that use ⇧⌘C. To start at login, use **Launch at Login** in
Encryptboard's menu-bar menu.

**After updating** you'll see the keychain and Accessibility prompts once more, because each
build is a new app to macOS. Approve the keychain prompt only right after you installed an
update yourself. If one appears at any other time, click **Deny**: something may be trying to
take over Encryptboard's key.

## Keys

| Key | Action |
|---|---|
| ⇧⌘C | Open / close |
| type | Search (all words must match) |
| ↑ ↓, hover | Select |
| Return, click | Paste |
| ⌘1 – ⌘9 | Paste one of the first nine items |
| ⌥P | Pin or unpin the selected item |
| ⌘ + letter | Paste the pin shown with that letter |
| ⌘⌫ | Delete the selected item |
| Esc, ⌘W | Close |

The menu-bar menu has **Lock**, **Clear History…** (pins are kept), **Launch at Login** and
**Quit**. The first time you open history after launch, it asks for Touch ID (or your
password); history then stays unlocked until you choose **Lock** or Encryptboard quits
(`idleLockMinutes` adds an idle lock). Copies made while
locked are still saved, and are encrypted with a key that needs Touch ID to read.

Optional settings: `defaults write dev.encryptboard.app historyLimit 500` (also
`previewDelayMs`, `idleLockMinutes`).

## How it keeps your history private

- Every item is encrypted on disk (AES-GCM). The master key is wrapped by a Secure Enclave key
  that can't leave the chip and needs Touch ID or your login password to use.
- There's no command-line interface, URL scheme, AppleScript dictionary or other way for
  programs to ask Encryptboard for data.
- The hardened runtime blocks debuggers and code injection. Fake key presses and clicks from
  other programs are ignored. The panel shows nothing to accessibility tools and asks macOS to
  leave it out of screenshots.
- **Why ad-hoc signing?** With an ad-hoc signature the app's identity is the hash of its code,
  so there's no signing key anyone could misuse to build an impostor that the keychain trusts.

It can't protect whatever is on the clipboard right now (any app can read that, with or without
a clipboard manager), the app you paste into, a Mac whose login password an attacker has, or
someone at the Mac while it is unlocked.
The full threat model and the security test results are in
[docs/SECURITY.md](docs/SECURITY.md); design decisions are in
[docs/DECISIONS.md](docs/DECISIONS.md).

## Uninstall

Quit Encryptboard from its menu, then:

```sh
rm -rf /Applications/Encryptboard.app ~/Library/Application\ Support/dev.encryptboard.app
defaults delete dev.encryptboard.app
tccutil reset Accessibility dev.encryptboard.app
```

and delete **"Encryptboard key"** in Keychain Access.

## Development

- `scripts/build.sh adhoc` builds what ships. `scripts/build.sh dev` builds with an Apple
  Development certificate (see D7). `scripts/build.sh qa` builds a test build with the input and
  capture protections off, for automated UI testing; never install it.
- `qa/attack.sh` attacks a running build the way malware would. Run it only against a
  throwaway install.
- Releases: pushing a tag like `v1.0.0` builds the app on GitHub Actions and publishes
  `Encryptboard.zip` on the Releases page.

## License

MIT, see [LICENSE](LICENSE).
