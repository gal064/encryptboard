import Foundation

enum ClipKind: String, Codable {
    case text, image, file
}

/// Pasteboard type name → raw data, exactly as copied.
typealias ClipContents = [String: Data]

/// Metadata for one history entry. Lives in the encrypted index; the copied data lives in
/// its own encrypted file under items/.
struct ClipItem: Codable, Equatable {
    let id: UUID
    /// Single-line text shown in the list and used for search. Empty for sensitive items.
    var title: String
    var kind: ClipKind
    var thumbnail: Data?
    var firstCopied: Date
    var lastUsed: Date
    var copies: Int
    /// Pin letter (⌘<letter> pastes it). nil when not pinned.
    var pin: String?
    /// Marked secret by a password manager (org.nspasteboard.ConcealedType).
    var sensitive: Bool
    var sourceApp: String?
    var contentHash: String
    var byteSize: Int

    var searchText: String {
        sensitive ? (sourceApp ?? "") : title // the source app is a stand-in only for hidden items
    }
}
