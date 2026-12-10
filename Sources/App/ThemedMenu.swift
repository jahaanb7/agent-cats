import AppKit
import SwiftUI

/// Dresses an NSMenu in the bubble theme: paper rows, ink text in a monospaced face, a green hover,
/// pixel-square check marks. macOS draws system menus itself, so each row becomes a small custom view.
/// Submenus aren't supported (a view row can't open one); flatten them first.
enum ThemedMenu {
    static let width: CGFloat = 270

    static func theme(_ menu: NSMenu) {
        menu.appearance = NSAppearance(named: .aqua)
        menu.minimumWidth = width
        for item in menu.items {
            if item.isSeparatorItem {
                let sep = NSMenuItem(); sep.view = RuleView(); menu.insertItem(sep, at: menu.index(of: item)); menu.removeItem(item)
            } else if item.action == nil {
                item.view = HeaderView(item.title)
            } else {
                item.view = RowView(item)
            }
        }
    }

    static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let clip: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; return p }()
    static let ink = NSColor(Palette.ink), paper = NSColor(Palette.paper), soft = NSColor(Palette.soft)
    static let green = NSColor(Palette.green), line = NSColor(Palette.line)

    private final class HeaderView: NSView {
        let text: String
        init(_ t: String) { text = t.uppercased(); super.init(frame: NSRect(x: 0, y: 0, width: ThemedMenu.width, height: 30)) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            ThemedMenu.paper.setFill(); bounds.fill()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
                                                    .foregroundColor: ThemedMenu.soft, .kern: 0.8,
                                                    .paragraphStyle: ThemedMenu.clip]
            (text as NSString).draw(in: NSRect(x: 14, y: 8, width: bounds.width - 28, height: 16), withAttributes: a)
        }
    }

    private final class RuleView: NSView {
        init() { super.init(frame: NSRect(x: 0, y: 0, width: ThemedMenu.width, height: 9)) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            ThemedMenu.paper.setFill(); bounds.fill()
            ThemedMenu.line.withAlphaComponent(0.35).setFill()
            NSRect(x: 12, y: 4, width: bounds.width - 24, height: 1).fill()
        }
    }

    private final class RowView: NSView {
        let title: String
        let checked: Bool
        let enabled: Bool
        weak var item: NSMenuItem?
        var hover = false { didSet { needsDisplay = true } }

        init(_ item: NSMenuItem) {
            self.item = item; title = item.title; checked = item.state == .on; enabled = item.isEnabled
            super.init(frame: NSRect(x: 0, y: 0, width: ThemedMenu.width, height: 28))
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }

        override func mouseEntered(with event: NSEvent) { hover = enabled }
        override func mouseExited(with event: NSEvent) { hover = false }

        override func draw(_ dirtyRect: NSRect) {
            ThemedMenu.paper.setFill(); bounds.fill()
            let on = (hover || item?.isHighlighted == true) && enabled
            if on {
                ThemedMenu.green.setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
            }
            let fg = on ? ThemedMenu.paper : (enabled ? ThemedMenu.ink : ThemedMenu.soft)
            // Pixel-square check: a solid block when on, an empty frame when this is a toggle that is off.
            let box = NSRect(x: 15, y: bounds.midY - 3.5, width: 7, height: 7)
            if checked { fg.setFill(); box.fill() }
            (title as NSString).draw(in: NSRect(x: 30, y: 7, width: bounds.width - 42, height: 16),
                                     withAttributes: [.font: ThemedMenu.mono, .foregroundColor: fg, .paragraphStyle: ThemedMenu.clip])
        }

        override func mouseUp(with event: NSEvent) {
            guard enabled, let item, let action = item.action else { return }
            let target = item.target
            item.menu?.cancelTracking()
            DispatchQueue.main.async { NSApp.sendAction(action, to: target, from: item) }
        }
    }
}
