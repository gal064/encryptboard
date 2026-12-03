import AppKit
import os

/// Drops keyboard and mouse events that another program synthesized (CGEventPost,
/// AppleScript `keystroke`, automation tools). Without this, malware could open the panel
/// with a fake ⇧⌘C and press Return to paste history into a window it controls.
///
/// Every CGEvent records the Unix process ID of the program that posted it; events from real
/// hardware carry 0. docs/SECURITY.md lists what this blocks and what it costs (dictation and
/// voice-typing tools cannot type into the search field).
final class EncryptboardApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if InputGuard.isSynthetic(event) {
            guard event.type != .mouseMoved else { return } // too frequent to log
            InputGuard.log.notice("dropped synthetic \(event.type.rawValue, privacy: .public) from pid \(InputGuard.sourcePID(event), privacy: .public)")
            return
        }
        super.sendEvent(event)
    }

    // Nothing reachable through the accessibility API's focus or hit-test shortcuts either.
    override var accessibilityFocusedUIElement: Any? { nil }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
}

enum InputGuard {
    static let log = Logger(subsystem: "dev.encryptboard", category: "input")

    private static let guarded: Set<NSEvent.EventType> = [
        .keyDown, .keyUp, .flagsChanged,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        // Moves change the selected row (hover selects), so a program must not be able to aim.
        .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
    ]

    static func sourcePID(_ event: NSEvent) -> Int64 {
        event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
    }

    static func isSynthetic(_ event: NSEvent) -> Bool {
        #if EB_QA
        return false // QA builds only: automation must be able to drive the UI
        #else
        return guarded.contains(event.type) && sourcePID(event) != 0
        #endif
    }
}
