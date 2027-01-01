import AppKit
import Observation
import IOKit.ps

@MainActor @Observable final class Monitor {
    let fan: FanClient
    let store: UserDefaults
    let scroll: ScrollEngine
    // MenuBarExtra retains the hidden dashboard. Keep its dependencies separate
    // so a temperature change cannot animate offscreen gauges.
    // Wait for the first sample before reporting unavailable fan limits.
    private(set) var hasOverview = false
    var sample = Sample() {
        didSet { if !hasOverview { hasOverview = true } }
    }
    let menu: MenuBarOutput
    private(set) var popupVisible = false {
        didSet { menu.setPopupVisible(popupVisible) }
    }
    let loginItem: LoginItem
    var interval: Int {
        didSet {
            if !Self.intervals.contains(interval) { interval = 3 }
            guard interval != oldValue else { return }
            store.set(interval, forKey: "interval")
            schedule()
        }
    }
    @ObservationIgnored private var configuration: MenuConfiguration
    @ObservationIgnored private var pendingReset = SensorSampler.Reset.none
    @ObservationIgnored private var ticker: Task<Void, Never>?
    private let sampler = SensorSampler()
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private(set) var baselineRetry: Task<Void, Never>?
    @ObservationIgnored private var state = SamplingState.idle
    @ObservationIgnored private var powerEvents: CFRunLoopSource?
    @ObservationIgnored private var batteryStatus: BatteryStatus?
    @ObservationIgnored private var systemObservers: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored private var removeDisplayObservers: [() -> Void] = []

    private var canSample: Bool { state == .running }

    var scope: SensorScope {
        popupVisible ? .overview : configuration.temperature.menuScope
    }

    init(store: UserDefaults = .standard, tap: ScrollTap = ScrollEventTap(),
         fan: FanClient = FanClient(), loginItem: LoginItem = LoginItem()) {
        self.store = store
        self.scroll = ScrollEngine(store: store, tap: tap)
        let configuration = MenuBarPreferences(store: store).configuration
        self.configuration = configuration
        self.menu = MenuBarOutput(configuration: configuration)
        self.fan = fan
        self.loginItem = loginItem
        let saved = store.integer(forKey: "interval")
        self.interval = Self.intervals.contains(saved) ? saved : 3
        fan.onAutomaticConfirmed = { [weak self] in
            // The helper verified automatic mode. Retire the last manual reading
            // before the popup shrinks, so it cannot look like another app's lease.
            self?.sample.mode = Double(FanMode.automatic.rawValue)
            self?.sample.target = nil
        }
    }

    static let intervals = [1, 2, 3, 5, 10]

    func start(workspaceNotifications nc: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard state == .idle else { return }
        state = .running
        systemObservers = [
            nc.addObserver(of: NSWorkspace.self, for: .willSleep) { [weak self] _ in
                self?.setSleep(.system, asleep: true)
            },
            nc.addObserver(of: NSWorkspace.self, for: .didWake) { [weak self] _ in
                self?.setSleep(.system, asleep: false)
            }
        ]
        // The typed display messages use separate async callbacks. Preserve delivery order.
        func observeDisplay(_ name: Notification.Name, asleep: Bool) {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSleep(.display, asleep: asleep) }
            }
            removeDisplayObservers.append { nc.removeObserver(token) }
        }
        observeDisplay(NSWorkspace.screensDidSleepNotification, asleep: true)
        observeDisplay(NSWorkspace.screensDidWakeNotification, asleep: false)
        // Keep the callback on the main run loop, including while the user tracks a menu.
        powerEvents = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<Monitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.powerSourceChanged(BatteryStatus.current()) }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerEvents {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerEvents, .commonModes)
            batteryStatus = BatteryStatus.current()
        }
        schedule()
    }
    isolated deinit {
        stopObserving()
    }

    private func stopObserving() {
        if let powerEvents { CFRunLoopSourceInvalidate(powerEvents) }
        powerEvents = nil
        systemObservers.removeAll()
        for remove in removeDisplayObservers { remove() }
        removeDisplayObservers.removeAll()
        cancelBaselineRetry()
        stopTicker()
    }

    func setSleep(_ reason: SamplingState.Sleep, asleep: Bool) {
        let previous = state
        state.set(reason, asleep: asleep)
        guard state != previous else { return }
        if asleep {
            cancelBaselineRetry()
            stopTicker()
            // Display sleep alone never releases a manual fan lease.
            if reason == .system { fan.stop() }
        } else if canSample {
            pendingReset = .all
            scroll.reconcile()
            if powerEvents != nil { batteryStatus = BatteryStatus.current() }
            schedule()
        }
    }

    func powerSourceChanged(_ status: BatteryStatus?) {
        // Ignore time-remaining changes. A missing snapshot needs a registry read.
        guard canSample, status == nil || status != batteryStatus else { return }
        batteryStatus = status
        tick()
    }

    func configureMenu(_ next: MenuConfiguration) {
        guard next != configuration else { return }
        configuration = next
        if scope == .overview {
            menu.update(sample, configuration: next)
        } else if next.temperature != menu.configuration.temperature {
            // A menu-only sample lacks the other temperature. Keep the current
            // image until the new source arrives instead of flashing a dash.
            tick()
        } else {
            menu.update(menu.sample, configuration: next)
        }
    }

    func showPopup() {
        popupVisible = true
        scroll.reconcile()
        fan.refresh()
        tick()
    }

    func hidePopup() {
        popupVisible = false
        cancelBaselineRetry()
        if pendingReset == .none { pendingReset = .usage }
    }

    private func cancelBaselineRetry() {
        baselineRetry?.cancel()
        baselineRetry = nil
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }

    private func schedule() {
        stopTicker()
        guard canSample else { return }
        tick()
        let period = Duration.seconds(interval)
        ticker = Task(priority: .utility) { [weak self] in
            let clock = SuspendingClock()
            var deadline = clock.now
            while !Task.isCancelled {
                // Stay on the original cadence and skip missed samples after a delay.
                repeat { deadline += period } while deadline <= clock.now
                do { try await clock.sleep(until: deadline, tolerance: .milliseconds(150)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    func tick(allowBaselineRetry: Bool = true) {
        guard canSample, readTask == nil else { return }
        scroll.checkAccessIfNeeded()
        let status = batteryStatus
        let request = scope
        let manual = fan.active > 0
        let reset = pendingReset
        pendingReset = .none
        readTask = Task(priority: .utility) { [weak self, sampler] in
            let result = await sampler.read(status: status, scope: request, reset: reset)
            guard let self else { return }
            readTask = nil
            guard canSample else { return }
            // A wake, power event or source change can supersede a read in flight.
            guard pendingReset == .none, batteryStatus == status, request == scope else { tick(); return }
            // A sample started before the mode switch can still report forced mode.
            if request == .overview, manual != (fan.active > 0) { tick(); return }
            menu.update(result, configuration: configuration)
            guard request == .overview else { return }
            sample = result
            // CPU utilization needs two snapshots. Don't wait up to 10s after opening.
            if result.cpuUsage.total != nil {
                cancelBaselineRetry()
            } else if allowBaselineRetry && baselineRetry == nil {
                baselineRetry = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(300), clock: .suspending) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.baselineRetry = nil
                    guard self.scope == .overview, self.sample.cpuUsage.total == nil else { return }
                    self.tick(allowBaselineRetry: false)
                }
            }
        }
    }

    func finish() {
        state = .finished
        stopObserving()
        fan.stop()
        scroll.stop()
    }
}
