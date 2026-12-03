import Foundation

/// Clipboard history on disk. Every file is sealed by the Vault and bound to its role:
///
///     <dir>/index.enc          [ClipItem], written only while unlocked        context "index"
///     <dir>/items/<id>.enc     ClipContents for one item                      context "item:<id>"
///     <dir>/inbox/<ts>-<id>    ClipItem captured while locked, merged later   context "inbox:<id>"
///
/// Only inbox entries and the item files they name may be sealed to the public key (0x02).
/// Merging re-seals them with the master key; after that every file must be 0x01.
final class Store {
    private let vault: Vault
    private let itemsDir: URL
    private let inboxDir: URL
    private let indexURL: URL

    private(set) var items: [ClipItem] = []
    /// True while the index is decrypted in memory (between unlock and lock).
    private(set) var isLoaded = false

    static let pinLetters = Array("bdefghijklmnoprstuy").map(String.init) // skips ⌘A ⌘C ⌘Q ⌘V ⌘W ⌘X ⌘Z

    init(vault: Vault, directory: URL) {
        self.vault = vault
        itemsDir = directory.appendingPathComponent("items", isDirectory: true)
        inboxDir = directory.appendingPathComponent("inbox", isDirectory: true)
        indexURL = directory.appendingPathComponent("index.enc")
        createDirectories()
    }

    var unpinned: [ClipItem] { items.filter { $0.pin == nil }.sorted { $0.lastUsed > $1.lastUsed } }
    var pinned: [ClipItem] { items.filter { $0.pin != nil }.sorted { $0.pin! < $1.pin! } }

    /// True when history files exist on disk (used to refuse silently creating new keys).
    var historyExists: Bool {
        FileManager.default.fileExists(atPath: indexURL.path)
            || !((try? FileManager.default.contentsOfDirectory(atPath: itemsDir.path)) ?? []).isEmpty
    }

    // MARK: - Lifecycle

    /// Decrypts the index and merges copies captured while locked. Requires an unlocked vault.
    /// `expectIndex`: keys existed before this launch, so the first run already wrote an index.
    func load(expectIndex: Bool) throws {
        items = []
        if !FileManager.default.fileExists(atPath: indexURL.path) {
            // Deleted, perhaps to hide a swapped key: fail closed like an undecryptable index.
            if expectIndex { throw VaultError.historyUnreadable }
        } else {
            let sealed = try Data(contentsOf: indexURL) // a read error fails the unlock; nothing is overwritten
            // Damage, or a key that is not the one history was written with: fail closed.
            guard let plain = try? vault.open(sealed, context: "index") else { throw VaultError.historyUnreadable }
            items = try JSONDecoder().decode([ClipItem].self, from: plain)
        }
        isLoaded = true
        let merged = mergeInbox()
        prune()
        try saveIndex()
        // Delete inbox entries only once the index that contains them is saved.
        for file in merged { try? FileManager.default.removeItem(at: file) }
    }

    func unload() {
        items = []
        isLoaded = false
    }

    // MARK: - Changes

    func add(_ contents: ClipContents, _ item: ClipItem) {
        do {
            if isLoaded, let index = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
                items[index].lastUsed = item.lastUsed
                items[index].copies += 1
                Self.markSensitive(&items[index], if: item)
                try saveIndex()
                return
            }
            try write(vault.seal(PropertyListEncoder().encode(contents), context: itemContext(item.id)), to: itemURL(item.id))
            if isLoaded {
                items.append(item)
                prune()
                try saveIndex()
            } else {
                let name = "\(Int(item.firstCopied.timeIntervalSince1970 * 1000))-\(item.id.uuidString)"
                try write(vault.seal(JSONEncoder().encode(item), context: inboxContext(item.id)), to: inboxDir.appendingPathComponent(name))
            }
        } catch {
            NSLog("Encryptboard: could not save a copied item: \(error.localizedDescription)")
        }
    }

    func contents(of id: UUID) throws -> ClipContents {
        let plain = try vault.open(Data(contentsOf: itemURL(id)), context: itemContext(id))
        return try PropertyListDecoder().decode(ClipContents.self, from: plain)
    }

    func markUsed(_ id: UUID) {
        update(id) { $0.lastUsed = Date() }
    }

    /// Returns false when every pin letter is taken.
    @discardableResult
    func togglePin(_ id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        if item.pin != nil {
            update(id) { $0.pin = nil; $0.lastUsed = Date() }
            prune()
            try? saveIndex()
            return true
        }
        let used = Set(items.compactMap(\.pin))
        guard let letter = Self.pinLetters.first(where: { !used.contains($0) }) else { return false }
        update(id) { $0.pin = letter }
        return true
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: itemURL(id))
        try? saveIndex()
    }

    /// Deletes unpinned items and copies captured while locked. Pins stay.
    /// Requires the unlocked index, since only it knows which files belong to pins.
    func clear() {
        guard isLoaded else { return }
        items.removeAll { $0.pin == nil }
        let keep = Set(items.map { itemURL($0.id).lastPathComponent })
        for url in files(in: itemsDir) where !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        for url in files(in: inboxDir) { try? FileManager.default.removeItem(at: url) }
        try? saveIndex()
    }

    /// Removes every history file. Used when the keys are lost and the data is unreadable anyway.
    func eraseAll() {
        unload()
        try? FileManager.default.removeItem(at: indexURL)
        for dir in [itemsDir, inboxDir] {
            for url in files(in: dir) { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - Private

    private func update(_ id: UUID, _ change: (inout ClipItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        try? saveIndex()
    }

    /// Returns the inbox files that were handled (merged, duplicate or unreadable).
    private func mergeInbox() -> [URL] {
        createDirectories()
        var handled: [URL] = []
        for file in files(in: inboxDir).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            handled.append(file)
            guard let id = UUID(uuidString: String(file.lastPathComponent.drop { $0 != "-" }.dropFirst())),
                  let sealed = try? Data(contentsOf: file),
                  let plain = try? vault.open(sealed, context: inboxContext(id), allowPublicKeySealed: true),
                  var item = try? JSONDecoder().decode(ClipItem.self, from: plain),
                  item.id == id else { continue }
            // Already merged (inbox file left behind) or a forged ID: never touch the existing item.
            if items.contains(where: { $0.id == id }) { continue }
            item.pin = nil // a copy can never arrive pinned
            let now = Date() // nor from the future, to sit at the top for good
            item.lastUsed = min(item.lastUsed, now)
            item.firstCopied = min(item.firstCopied, now)
            let url = itemURL(id)
            if let index = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
                items[index].lastUsed = max(items[index].lastUsed, item.lastUsed)
                items[index].copies += 1
                Self.markSensitive(&items[index], if: item)
                try? FileManager.default.removeItem(at: url)
                continue
            }
            // Re-seal with the master key; after the merge only master-key data is accepted.
            guard let data = try? Data(contentsOf: url) else { continue }
            if data.first == 0x02 {
                guard let contents = try? vault.open(data, context: itemContext(id), allowPublicKeySealed: true),
                      let resealed = try? vault.seal(contents, context: itemContext(id)) else { continue }
                do { try write(resealed, to: url) } catch { handled.removeLast(); continue } // disk error: retry next unlock
            } else if (try? vault.open(data, context: itemContext(id))) == nil {
                continue // 0x01 is only valid when an earlier unlock re-sealed it but failed to save the index
            }
            items.append(item)
        }
        return handled
    }

    /// Copied again from a password manager: hide it from now on, even if first copied openly.
    private static func markSensitive(_ existing: inout ClipItem, if copy: ClipItem) {
        guard copy.sensitive, !existing.sensitive else { return }
        existing.sensitive = true
        existing.title = copy.title
        existing.sourceApp = copy.sourceApp
    }

    private func prune() {
        let limit = Settings.historyLimit
        let unpinned = self.unpinned
        guard unpinned.count > limit else { return }
        let drop = Set(unpinned[limit...].map(\.id))
        items.removeAll { drop.contains($0.id) }
        for id in drop { try? FileManager.default.removeItem(at: itemURL(id)) }
    }

    private func saveIndex() throws {
        guard isLoaded else { return }
        try write(vault.seal(JSONEncoder().encode(items), context: "index"), to: indexURL)
    }

    private func itemURL(_ id: UUID) -> URL { itemsDir.appendingPathComponent("\(id.uuidString).enc") }
    private func itemContext(_ id: UUID) -> String { "item:\(id.uuidString)" }
    private func inboxContext(_ id: UUID) -> String { "inbox:\(id.uuidString)" }

    private func files(in dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    private func createDirectories() {
        for dir in [itemsDir, inboxDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
