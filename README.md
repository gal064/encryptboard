# Encryptboard

A lightweight macOS clipboard manager in the spirit of Maccy, with history encrypted so that
no other program on your Mac can read it. Native Swift + AppKit.

- ⇧⌘C opens it; type to search; Return pastes into the app you were using.
- Keeps 200 items, images included; pins sit at the bottom.
- History is encrypted with a key held by the Secure Enclave and unlocked with Touch ID.

## Install

Requires Xcode and XcodeGen (`brew install xcodegen`).

```sh
scripts/install.sh   # builds the ad-hoc app and installs /Applications/Encryptboard.app
```

On first launch, and once after each update: allow the keychain prompt for "Encryptboard key"
(Always Allow), and allow Accessibility when asked (needed to paste). Quit other clipboard
managers that use ⇧⌘C. Deny any Encryptboard keychain prompt that appears when you did not just
install it: something may have tampered with its key (docs/SECURITY.md).

Other builds: `scripts/build.sh dev` (Apple Development certificate, see D7) and
`scripts/build.sh qa` (test build for automated QA; never install it).

## Docs

- [docs/DECISIONS.md](docs/DECISIONS.md): what was chosen and why
- [docs/SECURITY.md](docs/SECURITY.md): threat model and QA results
- `qa/attack.sh`: attacks a running build from the terminal
