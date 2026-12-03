import AppKit

/// The full item, shown beside the list after the selection rests on a row.
final class PreviewPanel {
    private let panel: NSPanel
    private let view = PreviewView()

    init() {
        panel = HiddenPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        #if !EB_QA
        panel.sharingType = .none
        #endif
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
    }

    func show(text: String?, image: NSImage?, footer: String, beside anchor: NSRect) {
        view.text = text.map { String($0.prefix(20000)) }
        view.image = image
        view.footer = footer
        let size = view.fittingContentSize()
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? anchor
        var x = anchor.maxX + 6
        if x + size.width > screen.maxX { x = anchor.minX - 6 - size.width }
        let y = max(screen.minY, anchor.maxY - size.height)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        view.needsDisplay = true
        panel.orderFront(nil)
    }

    func hide() {
        panel.orderOut(nil)
        view.text = nil
        view.image = nil
    }
}

/// A panel whose contents are invisible to the accessibility API.
final class HiddenPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

private final class PreviewView: NSView {
    var text: String?
    var image: NSImage?
    var footer = ""

    private static let maxSize = NSSize(width: 520, height: 600)
    private static let padding: CGFloat = 10
    private static let footerHeight: CGFloat = 20
    private static let textAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
    private static let footerAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    func fittingContentSize() -> NSSize {
        let inner = NSSize(width: Self.maxSize.width - 2 * Self.padding, height: Self.maxSize.height - 2 * Self.padding - Self.footerHeight)
        var content = NSSize(width: 160, height: 18)
        if let image {
            let scale = min(inner.width / max(image.size.width, 1), inner.height / max(image.size.height, 1), 1)
            content = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        } else if let text {
            let bounds = (text as NSString).boundingRect(with: NSSize(width: inner.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], attributes: Self.textAttributes)
            content = NSSize(width: min(inner.width, ceil(bounds.width)), height: min(inner.height, ceil(bounds.height)))
        }
        let footerWidth = (footer as NSString).size(withAttributes: Self.footerAttributes).width
        return NSSize(
            width: max(content.width, footerWidth, 160) + 2 * Self.padding,
            height: content.height + Self.footerHeight + 2 * Self.padding
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let content = NSRect(x: Self.padding, y: Self.padding, width: bounds.width - 2 * Self.padding, height: bounds.height - 2 * Self.padding - Self.footerHeight)
        if let image {
            let scale = min(content.width / max(image.size.width, 1), content.height / max(image.size.height, 1), 1)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let rect = NSRect(x: content.minX, y: content.minY, width: size.width, height: size.height)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let text {
            (text as NSString).draw(with: content, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Self.textAttributes)
        }
        (footer as NSString).draw(at: NSPoint(x: Self.padding, y: bounds.height - Self.padding - 15), withAttributes: Self.footerAttributes)
    }
}
