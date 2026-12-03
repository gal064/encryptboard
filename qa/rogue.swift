// A stand-in for malware running as the user. Built ad-hoc signed, with no entitlements.
//   rogue pid <bundle-id>                 print running PIDs
//   rogue keychain <service>              try to read the key handle (legacy and data-protection)
//   rogue tfp <pid>                       try to get the app's task port (memory access)
//   rogue windows <pid>                   list the app's windows and their sharing state
//   rogue key <pid> <keycode> [cmd]       post a fake key press straight to the app
//   rogue hidkey <keycode> [cmd] [shift]  post a fake key press to the whole session
import AppKit
import CoreGraphics
import Foundation
import Security

func say(_ text: String) { print(text); fflush(stdout) }
let args = CommandLine.arguments
guard args.count >= 2 else { say("usage: rogue pid|keychain|tfp|windows|key|hidkey ..."); exit(2) }

switch args[1] {
case "pid":
    say(NSRunningApplication.runningApplications(withBundleIdentifier: args[2]).map { "\($0.processIdentifier)" }.joined(separator: " "))

case "keychain":
    for dataProtection in [false, true] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: args[2],
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        let label = dataProtection ? "data-protection" : "legacy"
        var result: CFTypeRef?
        let seen = SecItemCopyMatching(query as CFDictionary, &result)
        say("\(label): item visible = \(seen == errSecSuccess) (status \(seen))")
        guard seen == errSecSuccess else { continue }
        query[kSecReturnAttributes as String] = nil
        query[kSecReturnData as String] = true
        let read = SecItemCopyMatching(query as CFDictionary, &result)
        let bytes = (result as? Data)?.count ?? 0
        say("\(label): read secret = \(read == errSecSuccess) (status \(read), \(bytes) bytes)")
    }

case "tfp":
    var task: mach_port_t = 0
    let status = task_for_pid(mach_task_self_, pid_t(args[2])!, &task)
    say("task_for_pid status \(status): \(status == KERN_SUCCESS ? "GOT task port (memory readable)" : "denied")")

case "windows":
    let pid = Int(args[2])!
    let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where window[kCGWindowOwnerPID as String] as? Int == pid {
        let id = window[kCGWindowNumber as String] ?? "?"
        let onScreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
        let sharing = window[kCGWindowSharingState as String] ?? "?"
        let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
        say("\(id) onscreen=\(onScreen) sharingState=\(sharing) size=\(bounds["Width"] ?? "?")x\(bounds["Height"] ?? "?")")
    }

case "key":
    let pid = pid_t(args[2])!
    let code = CGKeyCode(args[3])!
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
        if args.count > 4 { event.flags = .maskCommand }
        event.postToPid(pid)
    }
    say("posted keycode \(code) to pid \(pid)")

case "hidkey":
    let code = CGKeyCode(args[2])!
    var flags: CGEventFlags = []
    if args.contains("cmd") { flags.insert(.maskCommand) }
    if args.contains("shift") { flags.insert(.maskShift) }
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
    say("posted keycode \(code) flags \(flags.rawValue) to the session")

default:
    say("unknown command \(args[1])")
    exit(2)
}
