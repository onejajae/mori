import AppKit
import Combine
import Observation

protocol ScrollTap: AnyObject {
    var wheelStep: Int { get set }
    var isActive: Bool { get set }
}
extension MouseTap: ScrollTap {}

@MainActor @Observable final class ScrollEngine {
    private(set) var mouseConnected = false
    var running = false
    var conflict = false
    var trusted = false
    // Zero uses macOS acceleration. All discrete wheels share this value.
    var wheelStep: Int {
        didSet {
            tap.wheelStep = wheelStep
            store.set(wheelStep, forKey: "wheelStep")
        }
    }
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
    private static let other = "com.pilotmoon.scroll-reverser"
    @ObservationIgnored private var applications: AnyCancellable?
    @ObservationIgnored private var lastAccessCheck = -Double.infinity

    init(store: UserDefaults = .standard, tap: ScrollTap = MouseTap(),
         mouse: MouseMonitoring = MouseMonitor(), hasAccess: @escaping () -> Bool = AXIsProcessTrusted) {
        self.store = store
        self.tap = tap
        self.mouse = mouse
        self.hasAccess = hasAccess
        let saved = store.object(forKey: "wheelStep") as? Int ?? 3
        wheelStep = (0...30).contains(saved) ? saved : 3
        enabled = store.bool(forKey: "reverseEnabled")
        tap.wheelStep = wheelStep
        updateMonitoring()
    }

    private func updateMonitoring() {
        guard enabled else { stop(); return }
        mouse.start { [weak self] connected in
            guard let self, enabled, mouseConnected != connected else { return }
            mouseConnected = connected
            if connected { monitorApplications() }
            else { stopReversing() }
        }
    }

    private func monitorApplications() {
        // runningApplications also tracks menu bar agents without Dock icons.
        conflict = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.other).isEmpty
        applications = NSWorkspace.shared.publisher(for: \.runningApplications, options: [.new])
            .map { apps in apps.contains { $0.bundleIdentifier == Self.other && !$0.isTerminated } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] otherRunning in
                guard let self, enabled, mouseConnected, conflict != otherRunning else { return }
                conflict = otherRunning
                reconcile()
            }
        reconcile()
    }

    // Retry promptly while awaiting access. A running tap needs only an
    // occasional permission check, using the existing timer rather than a new one.
    func checkAccessIfNeeded() {
        guard enabled, mouseConnected, !conflict else { return }
        let delay: TimeInterval = running ? 30 : 1
        if ProcessInfo.processInfo.systemUptime - lastAccessCheck >= delay { reconcile() }
    }

    func reconcile() {
        guard enabled, mouseConnected else { return }
        lastAccessCheck = ProcessInfo.processInfo.systemUptime
        let access = hasAccess()
        if trusted != access { trusted = access }
        let shouldRun = enabled && !conflict && trusted
        if tap.isActive != shouldRun { tap.isActive = shouldRun }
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
        applications = nil
        conflict = false
        trusted = false
        if tap.isActive { tap.isActive = false }
        if running { running = false }
    }
}
