import AppKit

protocol ListViewDelegate: AnyObject {
    func listSelectionChanged()
    func listActivated(_ index: Int)
}

/// Draws the rows itself: one line each, no per-row views, no animation. Content is hidden
/// from the accessibility tree so automation tools cannot read it.
final class ListView: NSView {
    static let rowHeight: CGFloat = 24
    static let dividerHeight: CGFloat = 9

    weak var delegate: ListViewDelegate?
    private(set) var rows: [ClipItem] = []
    /// Index of the first pinned row; rows before it are unpinned.
    private(set) var pinnedStart = 0
    private var thumbnails: [UUID: NSImage] = [:]
    var emptyText = "No items"

    var selected = -1 {
        didSet {
            guard selected != oldValue else { return }
            needsDisplay = true
            delegate?.listSelectionChanged()
        }
    }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    func setRows(_ rows: [ClipItem], pinnedStart: Int) {
        self.rows = rows
        self.pinnedStart = pinnedStart
        setFrameSize(NSSize(width: frame.width, height: max(contentHeight, Self.rowHeight)))
        needsDisplay = true
    }

    func clearCache() { thumbnails = [:] }

    var contentHeight: CGFloat {
        CGFloat(rows.count) * Self.rowHeight + (hasDivider ? Self.dividerHeight : 0)
    }

    private var hasDivider: Bool { pinnedStart > 0 && pinnedStart < rows.count }

    func rowRect(_ index: Int) -> NSRect {
        let divider = hasDivider && index >= pinnedStart ? Self.dividerHeight : 0
        return NSRect(x: 0, y: CGFloat(index) * Self.rowHeight + divider, width: bounds.width, height: Self.rowHeight)
    }

    func index(at point: NSPoint) -> Int? {
        rows.indices.first { rowRect($0).contains(point) }
    }

    func scrollToSelection() {
        guard rows.indices.contains(selected) else { return }
        scrollToVisible(rowRect(selected))
    }

    // MARK: - Drawing

    private static let font = NSFont.systemFont(ofSize: 13)
    private static let shortcutFont = NSFont.systemFont(ofSize: 11)
    private static let lineStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty else {
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor]
            (emptyText as NSString).draw(at: NSPoint(x: 12, y: 4), withAttributes: attributes)
            return
        }
        if hasDivider {
            let y = CGFloat(pinnedStart) * Self.rowHeight + Self.dividerHeight / 2
            NSColor.separatorColor.setFill()
            NSRect(x: 10, y: y, width: bounds.width - 20, height: 1).fill()
        }
        for index in rows.indices {
            let rect = rowRect(index)
            if rect.intersects(dirtyRect) { drawRow(index, in: rect) }
        }
    }

    private func drawRow(_ index: Int, in rect: NSRect) {
        let item = rows[index]
        let isSelected = index == selected
        if isSelected {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 5, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let textColor: NSColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = isSelected ? .alternateSelectedControlTextColor : .secondaryLabelColor

        var x: CGFloat = 12
        if let image = thumbnail(for: item) {
            let height: CGFloat = 18
            let width = min(48, image.size.width * height / max(image.size.height, 1))
            let target = NSRect(x: x, y: rect.minY + 3, width: width, height: height)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += width + 6
        }

        let shortcut = shortcutLabel(index)
        let shortcutWidth: CGFloat = shortcut.isEmpty ? 0 : 34
        if !shortcut.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.shortcutFont, .foregroundColor: secondary]
            let size = (shortcut as NSString).size(withAttributes: attributes)
            (shortcut as NSString).draw(at: NSPoint(x: rect.maxX - 12 - size.width, y: rect.minY + 5), withAttributes: attributes)
        }

        let title = item.sensitive ? "•••••••• \(item.sourceApp ?? "")" : item.title
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: item.sensitive ? secondary : textColor, .paragraphStyle: Self.lineStyle,
        ]
        let titleRect = NSRect(x: x, y: rect.minY + 3, width: rect.maxX - x - 12 - shortcutWidth, height: 18)
        (title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    private func shortcutLabel(_ index: Int) -> String {
        if index >= pinnedStart, let pin = rows[index].pin { return "⌘\(pin.uppercased())" }
        return index < pinnedStart && index < 9 ? "⌘\(index + 1)" : ""
    }

    private func thumbnail(for item: ClipItem) -> NSImage? {
        guard let data = item.thumbnail else { return nil }
        if let cached = thumbnails[item.id] { return cached }
        let image = NSImage(data: data)
        thumbnails[item.id] = image
        return image
    }

    // MARK: - Mouse

    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if let index = index(at: convert(event.locationInWindow, from: nil)) { selected = index }
    }

    /// The panel is movable by its background; a click on a row must paste, not drag.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if let index = index(at: convert(event.locationInWindow, from: nil)) { delegate?.listActivated(index) }
    }
}
