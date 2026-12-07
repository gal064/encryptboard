import Foundation

/// User-tunable values, stored in UserDefaults (`defaults write dev.encryptboard.app <key> <value>`).
/// Nothing here is secret; see docs/SECURITY.md for why tampering only affects availability.
enum Settings {
    private static let defaults = UserDefaults.standard

    static func register() {
        defaults.register(defaults: [
            "historyLimit": 200,
            "previewDelayMs": 200,
            "idleLockMinutes": 0, // off: unlock once per launch (D16)
        ])
    }

    /// Maximum number of unpinned items kept.
    static var historyLimit: Int { max(1, defaults.integer(forKey: "historyLimit")) }
    /// How long the selection must rest on an item before its full preview appears.
    static var previewDelay: TimeInterval { Double(max(0, defaults.integer(forKey: "previewDelayMs"))) / 1000 }
    /// Lock after this many minutes without using the panel. 0 (the default) disables the idle lock.
    static var idleLockMinutes: Int { max(0, defaults.integer(forKey: "idleLockMinutes")) }

    static let pollInterval: TimeInterval = 0.25 // copies closer together than this keep only the last
    static let maxItemBytes = 20 * 1024 * 1024
}
