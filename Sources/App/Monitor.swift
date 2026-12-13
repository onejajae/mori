import SwiftUI
import ServiceManagement
import IOKit.ps

enum Metric {
    case cpu, gpu, fan, battery
    var label: String {
        switch self {
        case .cpu: return "CPU 온도"
        case .gpu: return "GPU 온도"
        case .fan: return "팬 속도"
        case .battery: return "배터리 잔량"
        }
    }
    func display(_ s: Sample) -> (String, String) {
        switch self {
        case .cpu: return ("CPU", s.cpu.show("°"))
        case .gpu: return ("GPU", s.gpu.show("°"))
        case .fan: return ("FAN", s.fanPercent.show("%"))
        case .battery: return ("BAT", s.battery.level.map { "\($0)%" } ?? "–")
        }
    }
}

enum MenuTemperature: String, CaseIterable {
    case cpu, gpu

    var label: String { self == .cpu ? "CPU" : "GPU" }
    var title: String { label + " 평균" }
    var menuScope: SensorScope { self == .cpu ? .menuCPU : .menuGPU }
    var metric: Metric { self == .cpu ? .cpu : .gpu }
}

struct MenuConfiguration: Equatable {
    var temperature: MenuTemperature = .cpu
    var battery: BatteryPosition? = .right

    var orderedMetrics: [Metric] {
        let readings = [temperature.metric, .fan]
        switch battery {
        case .left: return [.battery] + readings
        case .right: return readings + [.battery]
        case nil: return readings
        }
    }
}

// Compare just what the two rows and optional battery icon draw. The sensor
// name and battery status belong to the tooltip, not the image.
struct MenuPixels: Equatable {
    let degrees: Double?
    let fan: Double?
    let placement: BatteryPosition?
    let level: Int?
    let bolt: Battery.Bolt

    init(_ sample: Sample, configuration: MenuConfiguration) {
        let temperature = configuration.temperature == .cpu ? sample.cpu : sample.gpu
        degrees = temperature.flatMap { $0.isFinite ? $0.rounded(.toNearestOrEven) : nil }
        fan = sample.fanPercent?.rounded(.toNearestOrEven)
        placement = configuration.battery
        level = placement == nil ? nil : sample.battery.level
        bolt = level == nil ? .none : sample.battery.bolt
    }
}

@MainActor @Observable final class Monitor {
    let fan: FanClient
    let store: UserDefaults
    let scroll: ScrollEngine
    // MenuBarExtra retains the hidden dashboard. Keep its dependencies separate
    // so a temperature change cannot animate offscreen gauges.
    var sample = Sample()
    let menu: MenuBarOutput
    private(set) var popupVisible = false {
        didSet { menu.setPopupVisible(popupVisible) }
    }
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    var login: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }
    var warning = ""
    var interval: Int {
        didSet { store.set(interval, forKey: "interval"); schedule() }
    }
    private let loginService: ServiceRegistration
    private let openLoginSettings: () -> Void
    @ObservationIgnored private var configuration: MenuConfiguration
    @ObservationIgnored private var pendingReset = SensorSampler.Reset.none
    @ObservationIgnored private var page: Page = .home
    @ObservationIgnored private var timer: Timer?
    private let sampler = SensorSampler()
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var state = SamplingState.idle
    @ObservationIgnored private var powerEvents: CFRunLoopSource?
    @ObservationIgnored private var batteryStatus: BatteryStatus?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private var canSample: Bool { state == .running }

    var scope: SensorScope {
        popupVisible && page == .home ? .overview : configuration.temperature.menuScope
    }

    init(store: UserDefaults = .standard, tap: ScrollTap = MouseTap(),
         fan: FanClient = FanClient(), loginService: ServiceRegistration = SMAppService.mainApp,
         openLoginSettings: @escaping () -> Void = { SMAppService.openSystemSettingsLoginItems() }) {
        self.store = store
        self.scroll = ScrollEngine(store: store, tap: tap)
        let configuration = MenuBarPreferences(store: store).configuration
        self.configuration = configuration
        self.menu = MenuBarOutput(configuration: configuration)
        self.fan = fan
        self.loginService = loginService
        self.openLoginSettings = openLoginSettings
        let saved = store.integer(forKey: "interval")
        self.interval = Self.intervals.contains(saved) ? saved : 3
    }

    static let intervals = [1, 2, 3, 5, 10]

    func start() {
        guard state == .idle else { return }
        state = .running
        let nc = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ reason: SamplingState.Sleep, asleep: Bool) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSleep(reason, asleep: asleep) }
            })
        }
        observe(NSWorkspace.willSleepNotification, .system, asleep: true)
        observe(NSWorkspace.didWakeNotification, .system, asleep: false)
        observe(NSWorkspace.screensDidSleepNotification, .display, asleep: true)
        observe(NSWorkspace.screensDidWakeNotification, .display, asleep: false)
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
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        timer?.invalidate()
        timer = nil
    }

    func setSleep(_ reason: SamplingState.Sleep, asleep: Bool) {
        let previous = state
        state.set(reason, asleep: asleep)
        guard state != previous else { return }
        if asleep {
            timer?.invalidate()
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
    func refreshLogin() {
        loginStatus = loginService.status
    }

    func setLogin(_ enabled: Bool) {
        do {
            refreshLogin()
            if enabled && !login { try loginService.register() }
            if !enabled && login { try loginService.unregister() }
            refreshLogin()
            warning = ""
            if enabled && loginStatus == .requiresApproval { openLoginSettings() }
        } catch {
            refreshLogin()
            warning = error.localizedDescription
        }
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
        resetUsage()
    }

    func selectPage(_ next: Page) {
        guard page != next else { return }
        page = next
        if page == .settings { resetUsage() }
        else if popupVisible { tick() }
    }

    private func resetUsage() {
        if pendingReset == .none { pendingReset = .usage }
    }

    func schedule() {
        timer?.invalidate()
        guard canSample else { return }
        tick()
        let t = Timer(timeInterval: Double(interval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func tick(allowBaselineRetry: Bool = true) {
        guard canSample, readTask == nil else { return }
        scroll.checkAccessIfNeeded()
        let status = batteryStatus
        let request = scope
        let reset = pendingReset
        pendingReset = .none
        readTask = Task(priority: .utility) { [weak self, sampler] in
            let result = await sampler.read(status: status, scope: request, reset: reset)
            guard let self else { return }
            readTask = nil
            guard canSample else { return }
            // A wake, power event or source change can supersede a read in flight.
            guard pendingReset == .none, batteryStatus == status, request == scope else { tick(); return }
            menu.update(result, configuration: configuration)
            guard request == .overview else { return }
            sample = result
            // CPU utilization needs two snapshots. Don't wait up to 10s after opening.
            if allowBaselineRetry && result.cpuUsage.total == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, self.scope == .overview, self.sample.cpuUsage.total == nil else { return }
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
