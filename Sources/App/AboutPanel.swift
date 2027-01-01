import AppKit

@MainActor enum AboutPanel {
    private static weak var current: NSPanel?

    static func show() {
        // Let the status menu finish tracking and restore focus before requesting it.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { present() }
        }
    }

    private static func present() {
        if current?.isVisible != true {
            // AppKit returns no window handle. Only claim the panel this call shows,
            // never an existing menu bar popover or another visible panel.
            let visible = NSApp.windows.filter(\.isVisible)
            NSApp.orderFrontStandardAboutPanel(nil)
            current = NSApp.windows.first { $0 is NSPanel && $0.isVisible && !visible.contains($0) } as? NSPanel
            current?.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
        // This is an explicit menu command. A cooperative activate() request
        // alone can leave keyboard focus in the foreground app.
        NSApp.activate(ignoringOtherApps: true)
        current?.makeKeyAndOrderFront(nil)
        // Activation can be deferred or declined for a menu bar agent.
        if !NSApp.isActive { current?.orderFrontRegardless() }
    }
}
