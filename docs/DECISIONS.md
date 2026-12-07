# Encryptboard decisions

Each entry: what we chose, why, and what we gave up. Newest decisions go at the bottom.
Change a decision by adding a new entry that replaces it, not by editing history.

## D1. Goal

A Maccy-style clipboard manager whose history no other program on the Mac can read:
not malware you downloaded, not an AI agent with shell access. Passwords can be kept in
history because the history is encrypted, not by ignoring them.

## D2. Native Swift + AppKit, no SwiftUI, no GPUI

- **Why:** lowest memory and CPU; direct access to the Secure Enclave, Keychain, window
  capture exclusion and event source checks.
- **Rejected:** GPUI (Rust, own GPU renderer, heavier, none of the security APIs built in);
  SwiftUI (animates by default, extra overhead).
- **Target:** under ~30 MB idle, 0% idle CPU, panel visible within one frame.

## D3. Keys: Secure Enclave key protects a master key

- A Secure Enclave P-256 key, created with `.privateKeyUsage + .userPresence`, wraps a random
  256-bit master key. The private key never leaves the chip; using it needs Touch ID or the login
  password.
- One keychain item (D7) holds both the Secure Enclave key's handle and the wrapped master key.
  Keeping the wrapped master out of the file system means planting a master key needs keychain
  access, not just file access. The item is read and written only in the login keychain, opened
  by path: searching the keychain list would let a program put its own keychain first.
- QA found that any program can overwrite a login-keychain item's data without a prompt (it
  cannot read or delete it). After that, Encryptboard's next launch asks for keychain access out
  of the blue: deny it. **That prompt is the real defense.** If it is allowed anyway, a planted
  key usually can't decrypt the existing history, so the unlock fails closed (D5), as it does when
  the index is missing; but an attacker who also forges an empty index gets every later copy.
- Every ciphertext is bound to its role with AES-GCM associated data (`master`, `index`,
  `item:<id>`, `inbox:<id>`), so files cannot be swapped between roles or items.
- While unlocked, history is sealed with the master key (AES-GCM, format byte `0x01`).
- **Why:** one Touch ID per unlock, then everything is fast symmetric crypto.

## D4. Capturing while locked

- New copies are sealed to the Secure Enclave public key (ephemeral ECDH + HKDF-SHA256 +
  AES-GCM, format byte `0x02`) into `inbox/`. Sealing needs no secret, so nothing is unlocked to
  capture.
- At the next unlock the inbox is decrypted, de-duplicated, re-sealed with the master key and
  merged. Inbox files are deleted only after the index that contains them is saved.
- Anyone who knows the public key can produce `0x02` data, so only inbox entries (and the item
  files they name, before the merge) may be `0x02`; the index and merged items must be `0x01`.
  Merged copies never arrive pinned, never reuse an existing item's ID, must point at a `0x02`
  item file (or one an interrupted merge already re-sealed), and get their dates clamped to now.
  An entry whose data can't be written yet stays in the inbox for the next unlock. Planting an unpinned item this way is no worse
  than copying something to the clipboard, which any app can do.
- The public key is derived from the keychain handle at launch, not read from a file, so
  malware cannot swap in its own key to receive future copies.

## D5. Storage layout

- `~/Library/Application Support/<bundle id>/`: `index.enc` (metadata incl. titles and
  thumbnails), `items/<id>.enc` (copied data), `inbox/`. Folders 0700, files 0600.
- Per-item files keep image writes cheap. The index stays in memory only while unlocked.
- An index that fails to decrypt (damage, or a key that is not the one history was written
  with) fails closed: a critical alert offers Quit (default) or Reset History, and nothing new is
  saved with the suspect key. A read error fails the unlock too. Nothing is overwritten.
- If the keychain item is missing but history files exist, the app refuses to create new keys
  and asks: Quit (default), Try Again, or Reset History. A stray Return never erases history.

## D6. No ways in from other programs

No command-line interface, URL scheme, AppleScript dictionary, XPC service or Services menu.
This is the hole that made CopyQ readable by any program.

## D7. Signing: ad-hoc by default

**Decision (replaces the earlier "two builds" plan):** ship ad-hoc signed builds
(`scripts/build.sh adhoc`, installed by `scripts/install.sh`). Bundle ID `dev.encryptboard.app`,
key record in the login keychain.

- **Why ad-hoc:** an ad-hoc app's identity is the hash of its code, and there is no signing key
  on the Mac to steal or misuse. QA showed both alternatives could be impersonated:
  - Apple Development certificate: the key was set to let `codesign` use it silently, so any
    program could sign itself as the team, claim Encryptboard's keychain access group with the
    readable wildcard profile, and read the key record with no prompt (reproduced).
  - Self-made certificate: same problem whenever its key allows `codesign` without asking.
- **What protects the key record:** the login keychain's access list trusts only this exact
  build. Any other program reading it triggers a macOS password prompt naming that program
  (cancel it), and using the key still needs Touch ID.
- **The prompt's name proves nothing:** a modified, re-signed copy of Encryptboard produces the
  same "Encryptboard wants to use…" prompt (QA). Timing is the only cue: approve it only right
  after you ran `scripts/install.sh` yourself.
- **Cost:** every rebuild is a new identity. After an update, macOS asks once whether
  Encryptboard may use "Encryptboard key" (click Always Allow, only right after installing),
  and Accessibility must be allowed again. In regular use nothing is asked.
  `scripts/install.sh` removes the stale Accessibility entry so only one Encryptboard is ever
  listed. Tested: a rebuilt ad-hoc binary cannot read the previous build's item without that
  prompt.
- **dev mode kept as an option** (`scripts/build.sh dev`, bundle `dev.encryptboard.dev`):
  data-protection keychain, invisible to other programs, but only as strong as the Apple
  Development key. Use it only if that key is set to "Confirm before allowing access". If the
  membership lapses, it stops launching once its profile expires.
- Hardened runtime in every build (blocks debuggers and code injection; verified for ad-hoc:
  `lldb` attach is refused). `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` keeps development signing
  from adding `get-task-allow`; `scripts/build.sh` refuses to output an app with
  `get-task-allow` or without the hardened runtime.
- No notarization: built on this Mac, never quarantined.
- No App Sandbox: pasting needs posted key events, and in testing another app's container was
  readable without a prompt anyway; encryption is the real control.

## D8. Synthetic input is ignored

`EncryptboardApplication.sendEvent` drops key and mouse events whose CGEvent source process ID
is non-zero (posted by a program, not hardware). Otherwise malware could open the panel with a
fake ⇧⌘C and press Return to paste history into its own window.
- **Cost:** dictation and voice-typing tools (e.g. Wispr Flow) cannot type into the search field.
- Mouse moves are guarded too: hovering selects a row, so a program must not be able to aim.
- **Accepted risk:** the global hotkey (Carbon) cannot tell where it came from, so a program can
  open the panel with a fake ⇧⌘C while history is unlocked. It still cannot select, read or paste
  (those need real input), but if you then press Return believing you are typing elsewhere, the
  top item is pasted into whatever app is in front. The panel is in plain view when this happens.
  A check that C is physically down was tried and removed: without Input Monitoring the app can't
  see key state at all (the real hotkey never fired), and with it posted events count as down.
- The menu-bar menu has no "Open" item: accessibility tools can press menu items without any
  input event.

## D9. The window hides its content

- Panel and preview set `sharingType = .none` (excluded from screenshots and recording).
- Rows, preview and search field are drawn without accessibility elements; the panels report no
  accessibility children. Automation tools see an empty window.
- **Cost:** no VoiceOver support.

## D10. Locking (replaced by D16)

- Locks on screen lock, sleep, fast user switching, and after `idleLockMinutes` (default 60)
  without using the panel. Locking drops the master key, the decrypted index and cached
  thumbnails.
- Opening while locked asks for Touch ID (or the login password).

## D11. Password-manager copies are saved (encrypted)

- Items marked `org.nspasteboard.ConcealedType` are saved, unlike Maccy. Their text is never
  shown: the row reads `•••••••• <source app>` with no thumbnail, the preview stays hidden, and search only matches
  the source app.
- When pasted, they keep the concealed marker and the clipboard is cleared one second later if
  nothing else was copied (30 seconds when Accessibility is missing, so you can paste by hand).
  Not a setting: settings live in UserDefaults, which any program can change.
- Transient and auto-generated pasteboard contents are never saved.
- No password-looking regex: the point of encryption is that passwords may be kept.

## D12. Behaviour matched to Maccy

- ⇧⌘C toggles the panel; typing searches immediately (all words must match, case-insensitive).
  Search matches the item's text (file names for files); hidden items match only their source app.
- The clipboard is checked every 0.25 s (a cheap counter read); copies closer together than that
  keep only the last, as in Maccy.
- 200 unpinned items (`historyLimit`); pins don't count and sit in their own section fixed at the bottom (up to 8 rows visible, then it scrolls), so they stay visible however long the history is.
- Pasting moves the item to the top; copying something already in history moves it to the top.
- Every row is one line (newlines shown as ⏎, cut off with …); images show a thumbnail.
- The full item appears beside the list after the selection rests on it for `previewDelayMs`
  (default 200 ms); moving cancels it, so holding an arrow key doesn't flash previews.
- No animations anywhere (`animationBehavior = .none`, no transitions).
- Return or click pastes into the app that was in front: the panel never activates Encryptboard,
  and a posted ⌘V does the paste (needs Accessibility permission, like Maccy).
- Keys: ↑/↓ select, ⌘1–⌘9 paste the first nine, ⌘<letter> pastes a pin,
  ⌘⌫ deletes, Esc or ⌘W closes. ⌥P pins or unpins (user's choice).
- Pin letters: b d e f g h i j k l m n o p r s t u y (skips ⌘A ⌘C ⌘Q ⌘V ⌘W ⌘X ⌘Z). Pinning
  beeps when all are taken.
- Items over 20 MB are not saved. Text beats images when both are present (Office apps attach a
  picture of copied text). Copying several files keeps all of them.

## D13. Settings without a settings window

Values live in UserDefaults (`historyLimit`, `previewDelayMs`, `idleLockMinutes`). Another
program could change them. That mostly affects availability (e.g. a tiny history limit), but
`idleLockMinutes 0` turns the idle lock off; screen lock, sleep and user switching still lock.

## D14. QA build

`scripts/build.sh qa` builds "Encryptboard QA" (`dev.encryptboard.qa`) with the `EB_QA` flag,
which turns off the fake-input filter and screen-capture exclusion, so automated QA can drive and
see the UI, and keeps its key record in a file instead of the keychain, so QA never meets a
keychain prompt. It is signed with the Apple Development certificate when present so its
Accessibility grant survives rebuilds (`EB_QA_IDENTITY=-` signs ad-hoc). It is never installed,
and `scripts/build.sh` refuses to output any other build containing the QA marker.
After QA, remove its permission entries: `tccutil reset All dev.encryptboard.qa`. Security QA
runs against the ad-hoc build.

## D15. Known leaks accepted

File sizes reveal the approximate length of each item (ciphertext = plaintext + a fixed
overhead), and inbox file names carry the copy time. Padding was judged not worth the
complexity for a local clipboard history.

## D16. Unlock once per launch (replaces D10, amends D13)

- History locks only from the menu, on quit (the master key lives only in memory), and after
  `idleLockMinutes` without using the panel if that is set (default 0, off). Locking drops the
  master key, the decrypted index and cached thumbnails. The first open after launch, or after
  a lock, asks for Touch ID or the login password.
- Screen lock, sleep and fast user switching no longer lock.
- **Why:** Encryptboard defends against software running as you (malware, remote execution,
  AI agents, scripts), not people at the keyboard. Whoever can use your Mac unlocked can do far worse than read the clipboard, so
  keeping people out is the job of the Mac's own lock, and Encryptboard assumes anyone using
  the Mac can see history. Against programs, the prompt that matters is the first one: it
  guards the Secure Enclave key. Unlocked history is covered by D8, D9 and the hardened
  runtime. The extra locks prompted many times a day for none of this.
- **Cost:**
  - Anyone using your Mac while it is unlocked can open history with ⇧⌘C, including during the
    grace period before macOS asks for the password and after Apple Watch unlock.
  - The fake ⇧⌘C of D8 now works for the whole session, so for programs with Accessibility
    access, unlocked history rests on the D8 and D9 assumptions all day (SECURITY.md, both not
    yet verified).
  - D13 amended: a program can set `idleLockMinutes 0` and so switch off an idle lock you
    turned on.
