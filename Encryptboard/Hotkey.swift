import Carbon.HIToolbox
import Foundation

/// A system-wide hotkey. Carbon's RegisterEventHotKey needs no Accessibility or
/// Input Monitoring permission. It cannot tell a real key press from one a program posted,
/// and nothing available without Input Monitoring can either (docs/DECISIONS.md D8).
final class Hotkey {
    private static var action: (() -> Void)?
    private var ref: EventHotKeyRef?

    /// Returns nil when another app already owns the combination.
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        Hotkey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { Hotkey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4542_4344), id: 1) // "EBCD"
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return nil }
    }
}
