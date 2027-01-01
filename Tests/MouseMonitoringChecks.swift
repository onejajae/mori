import Foundation

@MainActor private final class TestMouse: MouseMonitoring {
    var connected = false { didSet { changed?(connected) } }
    private(set) var changed: ((Bool) -> Void)?
    func start(_ changed: @escaping (Bool) -> Void) {
        self.changed = changed
        changed(connected)
    }
    func stop() { changed = nil }
}

@MainActor extension Checks {
    func mouseMonitoring() {
        run("mouse classification") {
            let mouse = ["PrimaryUsagePage": 1, "PrimaryUsage": 2]
            func accepts(_ extra: [String: Any]) -> Bool {
                MouseMonitor.isMouse { extra[$0] ?? mouse[$0] }
            }
            check(accepts(["Transport": "USB"]), "standard USB mouse")
            check(accepts(["Transport": "Bluetooth", "HIDScrollAccelerationType": "HIDMouseScrollAcceleration"]),
                  "Bluetooth mouse")
            check(!accepts(["Built-In": true]), "built-in pointer")
            check(!accepts(["HIDScrollAccelerationType": "HIDTrackpadScrollAcceleration"]), "trackpad driver")
            check(!accepts(["Product": "Magic Trackpad"]), "external trackpad")
            check(!accepts(["DeviceUsagePairs": [["DeviceUsagePage": 13, "DeviceUsage": 5]]]), "touchpad usage")
            check(!accepts(["PrimaryUsage": 6]), "keyboard")
            check(!accepts(["VirtualHIDevice": true]), "virtual mouse")
        }
        run("scroll reversal follows mouse presence") {
            try withStore { store in
                let mouse = TestMouse()
                let tap = FakeTap()
                var checks = 0
                var allowed = true
                let engine = ScrollEngine(store: store, tap: tap, mouse: mouse) {
                    checks += 1
                    return allowed
                }
                defer { engine.stop() }
                check(mouse.changed == nil, "off does not observe devices")
                engine.enabled = true
                engine.checkAccessIfNeeded()
                engine.reconcile()
                check(mouse.changed != nil && !tap.isActive && checks == 0, "idle skips permission checks")
                mouse.connected = true
                check(tap.isActive && engine.running && checks == 1, "connect activates immediately")
                mouse.connected = false
                engine.checkAccessIfNeeded()
                engine.reconcile()
                check(!tap.isActive && !engine.running && checks == 1, "unplug stops access and retries")
                check(store.bool(forKey: "reverseEnabled"), "unplug keeps the preference")
                allowed = false
                mouse.connected = true
                check(!tap.isActive && checks == 2, "reconnect checks permission again")
                allowed = true
                engine.reconcile()
                check(tap.isActive, "grant starts reversal")
                allowed = false
                engine.reconcile()
                check(!tap.isActive && !engine.running, "revoking permission stops the active tap")
                allowed = true
                engine.reconcile()
                check(tap.isActive && engine.running, "restoring permission resumes reversal")
                engine.enabled = false
                check(!tap.isActive && mouse.changed == nil, "turning off removes both observers")
                engine.enabled = true
                check(tap.isActive, "already connected on enable")
                engine.stop()
                engine.reconcile()
                check(!tap.isActive && mouse.changed == nil, "shutdown releases both observers")
            }
        }
    }
}
