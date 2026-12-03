import AppKit
import Carbon.HIToolbox

/// The ⇧⌘C window: search field on top, history below, pins at the bottom.
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate, ListViewDelegate {
    private static let width: CGFloat = 450
    private static let searchHeight: CGFloat = 36
    private static let maxVisibleRows = 18

    private let store: Store
    private let onPaste: (ClipItem) -> Void
    private let panel: FloatingPanel
    private let search = SearchField()
    private let scrollView = NSScrollView()
    private let list = ListView()
    private let preview = PreviewPanel()
    private let separator = NSBox()
    private var previewTimer: Timer?

    var isVisible: Bool { panel.isVisible }

    init(store: Store, onPaste: @escaping (ClipItem) -> Void) {
        self.store = store
        self.onPaste = onPaste
        panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        super.init()
        panel.delegate = self
        panel.keyEquivalentHandler = { [weak self] in self?.handleKeyEquivalent($0) ?? false }

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        panel.contentView = background

        search.delegate = self
        search.autoresizingMask = [.width, .minYMargin]
        background.addSubview(search)

        separator.boxType = .separator
        separator.autoresizingMask = [.width, .minYMargin]
        background.addSubview(separator)

        list.delegate = self
        list.frame = NSRect(x: 0, y: 0, width: Self.width, height: ListView.rowHeight)
        list.autoresizingMask = [.width]
        scrollView.documentView = list
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.autoresizingMask = [.width, .height]
        background.addSubview(scrollView)
    }

    // MARK: - Showing

    func toggle() { isVisible ? hide() : show() }

    func show() {
        search.stringValue = ""
        reload()
        layout()
        list.selected = list.rows.isEmpty ? -1 : 0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        list.scrollToSelection()
        schedulePreview()
    }

    func hide() {
        previewTimer?.invalidate()
        preview.hide()
        panel.orderOut(nil)
    }

    /// Called on lock: drop everything decrypted that the UI holds.
    func forget() {
        hide()
        list.setRows([], pinnedStart: 0)
        list.clearCache()
    }

    /// Refreshes rows after the history changed (new copy while open, pin, delete).
    func refresh() {
        guard isVisible else { return }
        let selectedID = list.rows.indices.contains(list.selected) ? list.rows[list.selected].id : nil
        reload()
        let fallback = list.rows.isEmpty ? -1 : max(0, min(list.selected, list.rows.count - 1))
        list.selected = list.rows.firstIndex { $0.id == selectedID } ?? fallback
        list.needsDisplay = true
        schedulePreview() // the row under the selection may be a different item now
    }

    private func reload() {
        let words = search.stringValue.lowercased().split(separator: " ")
        let matches: (ClipItem) -> Bool = { item in
            let text = item.searchText.lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        let unpinned = store.unpinned.filter(matches)
        let pinned = store.pinned.filter(matches)
        list.emptyText = words.isEmpty ? "No items yet" : "No matches"
        list.setRows(unpinned + pinned, pinnedStart: unpinned.count)
    }

    /// Size for the whole history, so the window does not jump while searching.
    private func layout() {
        let rows = min(max(store.items.count, 1), Self.maxVisibleRows)
        let listHeight = CGFloat(rows) * ListView.rowHeight + ListView.dividerHeight + 6
        let height = Self.searchHeight + listHeight
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.midX - Self.width / 2, y: visible.midY - height / 2 + visible.height / 10)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.width, height: height)), display: false)

        let bounds = panel.contentView!.bounds
        search.frame = NSRect(x: 12, y: bounds.height - Self.searchHeight + 8, width: bounds.width - 24, height: 22)
        separator.frame = NSRect(x: 0, y: bounds.height - Self.searchHeight, width: bounds.width, height: 1)
        scrollView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - Self.searchHeight - 1)
        list.setFrameSize(NSSize(width: scrollView.contentSize.width, height: list.frame.height))
    }

    // MARK: - Actions

    private var selectedItem: ClipItem? {
        list.rows.indices.contains(list.selected) ? list.rows[list.selected] : nil
    }

    private func paste(_ item: ClipItem) {
        hide()
        onPaste(item)
    }

    private func move(_ delta: Int) {
        guard !list.rows.isEmpty else { return }
        list.selected = max(0, min(list.rows.count - 1, list.selected + delta))
        list.scrollToSelection()
    }

    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        // Ignore Caps Lock and keypad flags; only the real modifier keys count.
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .option, event.keyCode == UInt16(kVK_ANSI_P) { // ⌥P pins or unpins
            if let item = selectedItem {
                if !store.togglePin(item.id) { NSSound.beep() } // all pin letters taken
                refresh()
            }
            return true
        }
        guard modifiers == .command else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode == UInt16(kVK_Delete) { // ⌘⌫ deletes
            if let item = selectedItem { store.delete(item.id); refresh() }
            return true
        }
        switch key {
        case "w":
            hide()
            return true
        default:
            break
        }
        if let number = Int(key), (1 ... 9).contains(number) {
            if number - 1 < list.pinnedStart { paste(list.rows[number - 1]) }
            return true
        }
        if let item = list.rows.first(where: { $0.pin == key }) {
            paste(item)
            return true
        }
        return false // ⌘A ⌘C ⌘V ⌘X ⌘Z go to the search field
    }

    // MARK: - Preview

    private func schedulePreview() {
        previewTimer?.invalidate()
        preview.hide()
        guard let item = selectedItem else { return }
        let timer = Timer(timeInterval: Settings.previewDelay, repeats: false) { [weak self] _ in self?.showPreview(item) }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
    }

    private func showPreview(_ item: ClipItem) {
        guard isVisible, selectedItem?.id == item.id else { return }
        var text: String?
        var image: NSImage?
        if item.sensitive {
            text = "•••••••• hidden (from \(item.sourceApp ?? "a password manager"))"
        } else if let contents = try? store.contents(of: item.id) {
            switch item.kind {
            case .image:
                image = contents.values.lazy.compactMap { NSImage(data: $0) }.first
            case .file:
                // An image file previews as the image; other files as their names.
                let first = contents[ClipboardWatcher.fileURLsType].flatMap { String(data: $0, encoding: .utf8) }?
                    .split(separator: "\n").first.flatMap { URL(string: String($0)) }
                image = first.flatMap { ClipboardWatcher.image(atFile: $0, maxPixels: 1200) }
                if image == nil { text = item.title }
            case .text:
                text = contents[NSPasteboard.PasteboardType.string.rawValue].flatMap { String(data: $0, encoding: .utf8) } ?? item.title
            }
        }
        preview.show(text: text, image: image, footer: footer(item), beside: panel.frame)
    }

    private func footer(_ item: ClipItem) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        var parts = ["Copied \(item.copies)×", formatter.localizedString(for: item.lastUsed, relativeTo: Date())]
        if let app = item.sourceApp { parts.append(app) }
        if !item.sensitive { // a size would give away a password's length
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Delegates

    func controlTextDidChange(_ notification: Notification) {
        reload()
        list.selected = list.rows.isEmpty ? -1 : 0
        list.scrollToSelection()
        schedulePreview()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)): if let item = selectedItem { paste(item) }
        case #selector(NSResponder.cancelOperation(_:)): hide()
        default: return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    func listSelectionChanged() { schedulePreview() }

    func listActivated(_ index: Int) {
        if list.rows.indices.contains(index) { paste(list.rows[index]) }
    }
}

/// Never activates Encryptboard, so the app you were typing in keeps focus and receives the paste.
final class FloatingPanel: NSPanel {
    var keyEquivalentHandler: ((NSEvent) -> Bool)?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        #if !EB_QA
        sharingType = .none // excluded from screenshots and screen recording
        #endif
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    /// ⌥ shortcuts (⌥P) never reach performKeyEquivalent; without this the search field types "π".
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.contains(.option), keyEquivalentHandler?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        keyEquivalentHandler?(event) == true || super.performKeyEquivalent(with: event)
    }
}

final class SearchField: NSTextField {
    init() {
        super.init(frame: .zero)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 15)
        placeholderString = "Type to search"
        cell?.lineBreakMode = .byTruncatingTail
        cell?.isScrollable = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func isAccessibilityElement() -> Bool { false }
}
