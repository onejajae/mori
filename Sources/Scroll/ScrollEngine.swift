import AppKit
import Combine

protocol ScrollTap: AnyObject {
    var wheelStep: Int { get set }
    var isActive: Bool { get set }
}
extension MouseTap: ScrollTap {}

final class ScrollEngine: NSObject, ObservableObject {
    @Published var running = false
    @Published var conflict = false
    @Published var trusted = false
    // Zero uses macOS acceleration. All discrete wheels share this value.
    @Published var wheelStep: Int {
        didSet {
            tap.wheelStep = wheelStep
            store.set(wheelStep, forKey: "wheelStep")
        }
    }
    @Published var enabled: Bool {
        didSet {
            guard oldValue != enabled else { return }
            store.set(enabled, forKey: "reverseEnabled")
            monitorApplications()
        }
    }
    private let tap: ScrollTap
    private let store: UserDefaults
    private static let other = "com.pilotmoon.scroll-reverser"
    private var applications: AnyCancellable?
    private var lastAccessCheck = -Double.infinity

    init(store: UserDefaults = .standard, tap: ScrollTap = MouseTap()) {
        self.store = store
        self.tap = tap
        let saved = store.object(forKey: "wheelStep") as? Int ?? 3
        wheelStep = (0...30).contains(saved) ? saved : 3
        enabled = store.bool(forKey: "reverseEnabled")
        super.init()
        tap.wheelStep = wheelStep
        monitorApplications()
    }

    private func monitorApplications() {
        guard enabled else {
            stop()
            conflict = false
            return
        }
        // runningApplications also tracks menu bar agents without Dock icons.
        conflict = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.other).isEmpty
        applications = NSWorkspace.shared.publisher(for: \.runningApplications, options: [.new])
            .map { apps in apps.contains { $0.bundleIdentifier == Self.other && !$0.isTerminated } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] otherRunning in
                guard let self, enabled, conflict != otherRunning else { return }
                conflict = otherRunning
                reconcile()
            }
        reconcile()
    }

    @objc func toggleReversal(_ item: NSMenuItem) {
        enabled.toggle()
        item.state = enabled ? .on : .off
    }
    // Retry promptly while awaiting access. A running tap needs only an
    // occasional permission check, using the existing timer rather than a new one.
    func checkAccessIfNeeded() {
        guard enabled, !conflict else { return }
        let delay: TimeInterval = running ? 30 : 1
        if ProcessInfo.processInfo.systemUptime - lastAccessCheck >= delay { reconcile() }
    }

    func reconcile() {
        guard enabled else { return }
        lastAccessCheck = ProcessInfo.processInfo.systemUptime
        let access = AXIsProcessTrusted()
        if trusted != access { trusted = access }
        let shouldRun = enabled && !conflict && trusted
        if tap.isActive != shouldRun { tap.isActive = shouldRun }
        if running != tap.isActive { running = tap.isActive }
    }
    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    func stop() {
        applications = nil
        if tap.isActive { tap.isActive = false }
        if running { running = false }
    }
}
