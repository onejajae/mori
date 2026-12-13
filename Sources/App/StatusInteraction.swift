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

    static func present(for button: NSStatusBarButton, scroll: ScrollEngine) {
        guard let view = button.window?.contentView else { return }
        let menu = makeContextMenu(scroll: scroll)
        let origin = NSPoint(x: view.bounds.minX, y: view.isFlipped ? view.bounds.maxY : view.bounds.minY)
        button.highlight(true)
        defer { button.highlight(false) }
        menu.popUp(positioning: nil, at: origin, in: view)
    }

    static func makeContextMenu(scroll: ScrollEngine) -> NSMenu {
        let menu = NSMenu()
        let reverse = NSMenuItem(title: "스크롤 반전", action: #selector(ScrollEngine.toggleReversal(_:)), keyEquivalent: "")
        reverse.target = scroll
        reverse.state = scroll.enabled ? .on : .off
        menu.addItem(reverse)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Mori 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        return menu
    }
}
