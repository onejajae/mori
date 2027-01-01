import AppKit
import Observation

@MainActor @Observable final class ScrollEngine {
    private(set) var mouseConnected = false
    var running = false
    var trusted = false
    var enabled: Bool {
        didSet {
            guard oldValue != enabled else { return }
            store.set(enabled, forKey: "reverseEnabled")
            updateMonitoring()
        }
    }
    private let tap: ScrollTap
    private let mouse: MouseMonitoring
    private let hasAccess: () -> Bool
    private let store: UserDefaults
    @ObservationIgnored private var lastAccessCheck = -Double.infinity

    init(store: UserDefaults = .standard, tap: ScrollTap = ScrollEventTap(),
         mouse: MouseMonitoring = MouseMonitor(), hasAccess: @escaping () -> Bool = AXIsProcessTrusted) {
        self.store = store
        self.tap = tap
        self.mouse = mouse
        self.hasAccess = hasAccess
        enabled = store.bool(forKey: "reverseEnabled")
        updateMonitoring()
    }

    private func updateMonitoring() {
        guard enabled else { stop(); return }
        mouse.start { [weak self] connected in
            guard let self, enabled, mouseConnected != connected else { return }
            mouseConnected = connected
            if connected { reconcile() }
            else { stopReversing() }
        }
    }

    // Retry promptly while awaiting access. A running tap needs only an
    // occasional permission check, using the existing timer rather than a new one.
    func checkAccessIfNeeded() {
        guard enabled, mouseConnected else { return }
        let delay: TimeInterval = running ? 30 : 1
        if ProcessInfo.processInfo.systemUptime - lastAccessCheck >= delay { reconcile() }
    }

    func reconcile() {
        guard enabled, mouseConnected else { return }
        lastAccessCheck = ProcessInfo.processInfo.systemUptime
        let access = hasAccess()
        if trusted != access { trusted = access }
        if tap.isActive != access { tap.isActive = access }
        if running != tap.isActive { running = tap.isActive }
    }
    func requestAccess() {
        MoriRequestAccessibilityAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    func stop() {
        mouse.stop()
        mouseConnected = false
        stopReversing()
    }
    private func stopReversing() {
        trusted = false
        if tap.isActive { tap.isActive = false }
        if running { running = false }
    }
}
