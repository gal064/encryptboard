import AppKit
import Carbon.HIToolbox
import LocalAuthentication
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var vault: Vault!
    private var store: Store!
    private var panel: PanelController!
    private let watcher = ClipboardWatcher()
    private var hotkey: Hotkey?
    private var statusItem: NSStatusItem!
    private var lastUsed = Date()
    private var authenticating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.register()
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.encryptboard.app"
        let keyStore = Vault.KeyStore(rawValue: Bundle.main.object(forInfoDictionaryKey: "EBKeyStore") as? String ?? "") ?? .legacy
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleID, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        vault = Vault(service: bundleID, keyStore: keyStore)
        store = Store(vault: vault, directory: directory)
        panel = PanelController(store: store) { [weak self] item in self?.paste(item) }

        setUpMainMenu()
        setUpStatusItem()
        startVault()

        watcher.onCapture = { [weak self] contents, item in
            self?.store.add(contents, item)
            self?.panel.refresh()
        }
        watcher.start()

        hotkey = Hotkey(keyCode: kVK_ANSI_C, modifiers: cmdKey | shiftKey) { [weak self] in self?.togglePanel() }
        observeLockEvents()
    }

    // MARK: - Vault

    private func startVault() {
        do {
            // First run: new keys, already unlocked.
            if try vault.prepare(historyExists: store.historyExists) { try store.load(expectIndex: false) }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Encryptboard can't open its encrypted history"
            alert.informativeText = "\(error.localizedDescription)\n\nReset creates new keys and permanently erases the existing history."
            alert.addButton(withTitle: "Quit") // default: never destroy history on a stray Return
            alert.addButton(withTitle: "Try Again")
            alert.addButton(withTitle: "Reset History")
            switch runModal(alert) {
            case .alertSecondButtonReturn:
                startVault()
            case .alertThirdButtonReturn:
                vault.reset()
                store.eraseAll()
                startVault()
            default:
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func togglePanel() {
        lastUsed = Date()
        if panel.isVisible { panel.hide(); return }
        if vault.isUnlocked { panel.show(); return }
        unlock { [weak self] in self?.panel.show() }
    }

    /// Touch ID (or the login password), then the Secure Enclave releases the master key.
    private func unlock(then action: @escaping () -> Void) {
        guard !authenticating else { return }
        authenticating = true
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "open your clipboard history") { success, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.authenticating = false
                guard success else { return }
                do {
                    try self.vault.unlock(context: context)
                    try self.store.load(expectIndex: true)
                    self.lastUsed = Date()
                    action()
                } catch {
                    self.vault.lock()
                    self.store.unload()
                    NSLog("Encryptboard: unlock failed: \(error.localizedDescription)")
                    if case VaultError.historyUnreadable = error { self.refuseUnreadableHistory() } else { NSSound.beep() }
                }
            }
        }
    }

    /// Damage or tampering: the history was not written with this key. Stop rather than keep
    /// saving copies with a key that may not be ours.
    private func refuseUnreadableHistory() {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Your clipboard history couldn't be decrypted"
        alert.informativeText = "It was damaged, or something replaced Encryptboard's key. If you didn't reset Encryptboard yourself, treat this Mac as possibly compromised.\n\nReset creates new keys and permanently erases the existing history."
        alert.addButton(withTitle: "Quit") // default: never destroy history on a stray Return
        alert.addButton(withTitle: "Reset History")
        if runModal(alert) == .alertSecondButtonReturn {
            vault.reset()
            store.eraseAll()
            startVault()
        } else {
            NSApp.terminate(nil)
        }
    }

    /// Alerts need Encryptboard active; give focus back afterwards so the next paste lands
    /// in the app you were using instead of in Encryptboard.
    @discardableResult
    private func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if let previous, previous != NSRunningApplication.current { previous.activate() }
        return response
    }

    @objc private func lock() {
        panel.forget()
        store.unload()
        vault.lock()
    }

    private func paste(_ item: ClipItem) {
        lastUsed = Date()
        guard let contents = try? store.contents(of: item.id) else { NSSound.beep(); return }
        store.markUsed(item.id)
        Paster.paste(contents, sensitive: item.sensitive)
    }

    // MARK: - Auto-lock

    private func observeLockEvents() {
        let lockNow: (Notification) -> Void = { [weak self] _ in self?.lock() }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: lockNow)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: lockNow)
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: lockNow)

        let idle = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.vault.isUnlocked, !self.panel.isVisible else { return }
            let minutes = Settings.idleLockMinutes
            if minutes > 0, Date().timeIntervalSince(self.lastUsed) > Double(minutes) * 60 { self.lock() }
        }
        RunLoop.main.add(idle, forMode: .common)
    }

    // MARK: - Menus

    /// Accessory apps still need an Edit menu for ⌘C/⌘V/⌘A in the search field.
    private func setUpMainMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "lock.doc", accessibilityDescription: "Encryptboard")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // No "Open" item: accessibility tools can press menu items without real input (D8).
        let hint = hotkey == nil ? "⇧⌘C is taken by another app" : "Press ⇧⌘C to open"
        menu.addItem(withTitle: hint, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(withTitle: vault.isUnlocked ? "Lock" : "Locked", action: vault.isUnlocked ? #selector(lock) : nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Clear History…", action: vault.isUnlocked ? #selector(clearHistory) : nil, keyEquivalent: "")
        let login = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        if !Paster.hasAccessibility(prompt: false) {
            menu.addItem(withTitle: "Allow Pasting (Accessibility)…", action: #selector(requestAccessibility), keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Encryptboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear clipboard history?"
        alert.informativeText = "Pinned items are kept."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        if runModal(alert) == .alertFirstButtonReturn { store.clear() }
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSLog("Encryptboard: launch at login failed: \(error.localizedDescription)")
        }
    }

    @objc private func requestAccessibility() {
        _ = Paster.hasAccessibility(prompt: true)
    }
}
