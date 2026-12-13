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

@Observable final class Monitor {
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
    @ObservationIgnored private var needsSensorReset = false
    @ObservationIgnored private var page: Page = .home
    @ObservationIgnored private var timer: Timer?
    private let queue = DispatchQueue(label: "Mori.Measure", qos: .utility)
    @ObservationIgnored private lazy var reader = Reader()
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var screensAsleep = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var powerEvents: CFRunLoopSource?
    @ObservationIgnored private var batteryStatus: BatteryStatus?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private var canSample: Bool { !observers.isEmpty && !stopped && !sleeping && !screensAsleep }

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
        guard !stopped, observers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sleeping = true
            self?.timer?.invalidate()
            self?.fan.stop()
            self?.resetUsage()
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            sleeping = false
            resumeMonitoring()
        })
        observers.append(nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setScreensAsleep(true)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setScreensAsleep(false)
        })
        // Keep the callback on the main run loop, including while the user tracks a menu.
        powerEvents = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<Monitor>.fromOpaque(context).takeUnretainedValue()
            monitor.powerSourceChanged(BatteryStatus.current())
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerEvents {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerEvents, .commonModes)
            batteryStatus = BatteryStatus.current()
        }
        schedule()
    }
    deinit {
        if let powerEvents { CFRunLoopSourceInvalidate(powerEvents) }
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    func setScreensAsleep(_ asleep: Bool) {
        guard screensAsleep != asleep else { return }
        screensAsleep = asleep
        if asleep {
            // Display sleep pauses sampling only. Manual fan leases and the
            // helper's thermal watchdog must continue while the Mac is awake.
            timer?.invalidate()
            resetUsage()
        } else {
            resumeMonitoring()
        }
    }

    private func resumeMonitoring() {
        guard canSample else { return }
        needsSensorReset = true
        scroll.reconcile()
        if powerEvents != nil { batteryStatus = BatteryStatus.current() }
        schedule()
    }

    func powerSourceChanged(_ status: BatteryStatus?) {
        // Ignore time-remaining changes. A missing snapshot needs a registry read.
        guard !stopped, status == nil || status != batteryStatus else { return }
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
        queue.async { [self] in reader.resetCPUUsage() }
    }

    func schedule() {
        timer?.invalidate()
        guard canSample else { return }
        tick()
        let t = Timer(timeInterval: Double(interval), repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func tick(allowBaselineRetry: Bool = true) {
        guard canSample, !reading else { return }
        reading = true
        scroll.checkAccessIfNeeded()
        let status = batteryStatus
        let request = scope
        let reset = needsSensorReset
        needsSensorReset = false
        queue.async { [self] in
            if reset { reader.resetDisplaySensors() }
            // Fall back to polling if notification registration or the initial read failed.
            let result = reader.read(status: status ?? BatteryStatus.current(), scope: request)
            DispatchQueue.main.async { [self] in
                reading = false
                guard canSample else { return }
                // A wake, power event or source change can supersede a read in flight.
                guard !needsSensorReset, batteryStatus == status, request == scope else { tick(); return }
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
    }
    func finish() {
        stopped = true
        if let powerEvents { CFRunLoopSourceInvalidate(powerEvents) }
        powerEvents = nil
        timer?.invalidate()
        fan.stop()
        scroll.stop()
    }
}
