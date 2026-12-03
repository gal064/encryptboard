import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Puts an item back on the clipboard and pastes it into the app that was in front.
enum Paster {
    static func paste(_ contents: ClipContents, sensitive: Bool) {
        let pasteboard = NSPasteboard.general
        var items: [NSPasteboardItem]
        if let list = contents[ClipboardWatcher.fileURLsType].flatMap({ String(data: $0, encoding: .utf8) }) {
            items = list.split(separator: "\n").map { url in
                let item = NSPasteboardItem()
                item.setString(String(url), forType: .fileURL)
                return item
            }
        } else {
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: .init(type)) }
            items = [item]
        }
        guard let first = items.first else { return }
        first.setData(Data(), forType: ClipboardWatcher.ownType)
        // Keep the secret marker so other clipboard tools keep skipping it.
        if sensitive { first.setData(Data(), forType: ClipboardWatcher.concealedType) }
        // Secrets stay on this Mac (no Universal Clipboard).
        if sensitive { pasteboard.prepareForNewContents(with: .currentHostOnly) } else { pasteboard.clearContents() }
        pasteboard.writeObjects(items)
        let changeCount = pasteboard.changeCount

        let canPaste = hasAccessibility(prompt: !askedForAccessibility) // ask once per launch, not every paste
        askedForAccessibility = true
        if sensitive {
            // Without Accessibility you paste by hand, so leave it a little longer.
            DispatchQueue.main.asyncAfter(deadline: .now() + (canPaste ? 1 : 30)) {
                if pasteboard.changeCount == changeCount { pasteboard.clearContents() }
            }
        }
        guard canPaste else { return }
        // The panel never activates Encryptboard, so the previous app still owns keyboard
        // focus once the panel is hidden; a short delay lets the window server catch up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { postCommandV() }
    }

    private static var askedForAccessibility = false

    static func hasAccessibility(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}
