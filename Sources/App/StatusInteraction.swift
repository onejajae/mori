import AppKit

// MenuBarExtra can recreate buttons when screens or Spaces change. Do not
// retain their windows or walk the popup's view tree on every sensor update.
@MainActor final class StatusButtonCache {
    private let buttons = NSHashTable<NSStatusBarButton>.weakObjects()

    func invalidate() { buttons.removeAllObjects() }

    func resolve(in windows: @autoclosure () -> [NSWindow]) -> [NSStatusBarButton] {
        let attached = buttons.allObjects.filter { $0.window != nil }
        if !attached.isEmpty { return attached }
        let found = windows().compactMap { StatusInteraction.button(in: $0.contentView) }
        for button in found { buttons.add(button) }
        return found
    }
}

@MainActor enum StatusInteraction {
    static func isSecondary(_ event: NSEvent) -> Bool {
        event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    }

    static func button(in view: NSView?) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for child in view?.subviews ?? [] {
            if let button = button(in: child) { return button }
        }
        return nil
    }

    static func present(for button: NSStatusBarButton, model: Monitor) {
        guard let window = button.window, let screen = window.screen else { return }
        let menu = SettingsMenu.make(for: model)
        // On a notched screen the status button ends above the menu bar edge.
        // Keep the first item below that edge so AppKit doesn't scroll it away.
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let frame = screen.visibleFrame
        let x = anchor.minX + menu.size.width <= frame.maxX ? anchor.minX : anchor.maxX - menu.size.width
        let origin = NSPoint(x: max(frame.minX, x), y: min(anchor.minY, frame.maxY) - 6)
        button.highlight(true)
        defer { button.highlight(false) }
        menu.popUp(positioning: nil, at: origin, in: nil)
    }
}
