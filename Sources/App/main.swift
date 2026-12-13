import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var model = Monitor()
    private var clicks: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        // SwiftUI owns primary clicks. AppKit forwards secondary clicks on the
        // status button to this process, including Control-click on macOS 27.
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self, StatusInteraction.isSecondary(event),
                  let button = StatusInteraction.button(in: event.window?.contentView) else { return event }
            StatusInteraction.present(for: button, scroll: self.model.scroll)
            return nil
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let clicks { NSEvent.removeMonitor(clicks) }
        model.finish()
    }
}

struct MoriApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PopupContent(model: delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

#if FAN_DIAGNOSTICS
if CommandLine.arguments.contains("--check-fan") { exit(LiveFanCheck.run(checkMotion: CommandLine.arguments.contains("--check-motion"))) }
#endif
MoriApp.main()
