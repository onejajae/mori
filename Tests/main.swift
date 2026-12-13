import ServiceManagement
import SwiftUI
import AppKit
import IOKit.ps
var checks = 0
func check(_ passes: Bool, _ name: String) {
    guard passes else { print("FAIL", name); exit(1) }
    checks += 1
}
let policy = FanPolicy(minimum: 2317, maximum: 6550)!
check(FanPolicy(minimum: 2317.2, maximum: 6550.9)?.limits == 2318...6550, "round limits inward")
for (low, high) in [(499.0, 5000.0), (11001, 11500), (500, 12001), (500.1, 501.5), (.nan, 2000), (500, .infinity)] {
    check(FanPolicy(minimum: low, maximum: high) == nil, "invalid fan limits")
}
check(FanMode(3)?.isAutomatic == true && FanMode(0)?.isAutomatic == true, "automatic SMC modes")
check(FanMode(nil) == nil && FanMode(.nan) == nil && FanMode(0.1) == nil && FanMode(2) == nil, "unknown mode")
check(FanContract.heartbeatInterval < FanContract.replyTimeout &&
      FanContract.heartbeatInterval + FanContract.replyTimeout < FanContract.leaseDuration &&
      FanContract.watchdogInterval < FanContract.heartbeatInterval, "watchdog, heartbeat, timeout and lease ordering")
check(policy.target(-1, hottest: 45) == nil, "no curve mode")
check(policy.target(2317, hottest: 55) == 2317, "hardware minimum")
check(policy.target(6550, hottest: 55) == 6550, "hardware maximum")
check(policy.target(2200, hottest: 55) == nil, "block below minimum")
check(policy.target(6551, hottest: 55) == nil, "block above maximum")
check(policy.target(3500, hottest: 55) == 3500, "manual RPM")
check(policy.target(2317, hottest: 80) == 6550, "minimum thermal override")
check(policy.target(6550, hottest: 90) == nil, "thermal trip")
check(policy.target(2317, hottest: .nan) == nil, "temperature unavailable")
var readbacks: [Double?] = [0, nil, 0, 2317]
check(FanReadback.wait(attempts: 6, delay: 0) {
    FanReadback.matches(mode: 1, target: readbacks.removeFirst(), request: 2317)
} && readbacks.isEmpty, "delayed target acknowledged after successful write")
var pollCount = 0
check(!FanReadback.wait(attempts: 3, delay: 0) {
    pollCount += 1
    return FanReadback.matches(mode: 1, target: 0, request: 2317)
} && pollCount == 3, "persistent mismatch times out")
check(!FanReadback.matches(mode: 0, target: 2317, request: 2317), "do not accept old automatic target")
var fanSample = Sample()
check(FanControlMode.manual.request(for: fanSample) == nil, "missing limits")
check(FanControlMode.automatic.request(for: fanSample) == 0, "automatic release")
fanSample.low = 2317
fanSample.high = 6550
fanSample.mode = 0
fanSample.rpm = 0
check(FanControlMode.manual.request(for: fanSample) == 2317, "stopped fan starts at hardware minimum")
fanSample.rpm = 3567
check(FanControlMode.manual.request(for: fanSample) == 3567, "hold current speed")
fanSample.rpm = 6700
check(FanControlMode.manual.request(for: fanSample) == 6550, "cap at hardware maximum")
check(FanControlMode.selected(for: fanSample, active: 0) == .automatic, "system automatic")
fanSample.mode = 1
check(FanControlMode.selected(for: fanSample, active: 0) == nil, "external control")
check(FanControlMode.selected(for: fanSample, active: 3500) == .manual, "manual selection")
for (rpm,visible,reduced,expected) in [(0.0,true,false,0.0),(3275,true,false,1),(6550,true,false,2),
                                      (5000,false,false,0),(6000,true,true,0)] {
    check(RotorMotion.rate(rpm:rpm,limit:6550,visible:visible,reduced:reduced) == expected, "fan animation speed")
}
var motion = RotorMotion()
motion.change(to: 1, at: 0)
check(motion.turns(at:0.25) == 0.25,"quarter turn")
motion.change(to: 2, at:0.25)
check(motion.turns(at:0.25) == 0.25 && motion.turns(at:0.5) == 0.75, "smooth change of speed")
motion.change(to:0, at:0.5)
check(motion.turns(at:100) == 0.75, "stationary fan")
final class FakeRegistration: ServiceRegistration {
    var status = SMAppService.Status.notRegistered
    var registrations = 0
    func register() { registrations += 1; status = .requiresApproval }
    func unregister() { status = .notRegistered }
}
let service = FakeRegistration()
var prompts = 0
let fakeClient = FanClient(service: service, requestApproval: { prompts += 1 })
check(service.registrations == 0 && prompts == 0, "read-only startup")
fakeClient.apply(3500)
check(service.registrations == 1 && prompts == 1 && fakeClient.active == 0 && !fakeClient.busy, "defer until approval")
fakeClient.apply(3500)
check(service.registrations == 1 && prompts == 2 && !fakeClient.busy, "pending approval does not re-register")
service.status = .enabled
fakeClient.refresh()
check(fakeClient.message.isEmpty && fakeClient.active == 0, "no delayed hardware request")
check(fakeClient.prepareManualAccess() && service.registrations == 1 && prompts == 2, "approved service reused")
var lease = Lease()
let owner = UUID()
lease.renew(owner, 0)
check(!lease.valid(UUID(), 2) && lease.valid(owner, 11), "owner")
check(!lease.valid(owner, 12), "watchdog")
let b = Battery(["Voltage":12000,"InstantAmperage":2000,"ExternalConnected":true,
                 "PowerTelemetryData":["SystemPowerIn":42000,"SystemLoad":18000]])
check(b.watts == 24 && b.input == 42 && b.load == 18, "charging")
let d = Battery(["Voltage":12000,"Amperage":NSNumber(value:UInt64(bitPattern: -1000))])
check(d.watts == -12 && d.chargeWatts == 0, "unsigned discharge")
check(Battery().watts == nil, "missing battery")
let pausedDescription: [String: Any] = [
    kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 40,
    kIOPSMaxCapacityKey: 50, kIOPSPowerSourceStateKey: kIOPSACPowerValue,
    kIOPSIsChargingKey: false, kIOPSIsPresentKey: true
]
func source(_ changes: [String: Any] = [:]) -> BatteryStatus? {
    BatteryStatus(pausedDescription.merging(changes) { _, value in value })
}
let paused = source()!
check(paused.level == 80 && paused.plugged && !paused.charging, "capacity is relative to maximum")
check(source([kIOPSTypeKey: "UPS"]) == nil && source([kIOPSIsPresentKey: false]) == nil, "only present internal batteries")
check(source([kIOPSMaxCapacityKey: 0]) == nil && source([kIOPSCurrentCapacityKey: -1]) == nil,
      "reject incomplete power snapshots")
let charged = source([kIOPSIsChargingKey: true])!
let unplugged = source([kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue])!
let telemetry: [String: Any] = ["CurrentCapacity": 5, "ExternalConnected": false, "IsCharging": true,
                                "Voltage": 12000, "InstantAmperage": 1000,
                                "PowerTelemetryData": ["SystemPowerIn": 21000]]
let held = Battery(telemetry, status: paused)
check(held.level == 80 && held.bolt == .outline && held.state == "충전 대기", "IOPS state wins over the registry")
check(held.input == 21 && held.watts == 12, "registry still provides power telemetry")
check(Battery(telemetry, status: charged).bolt == .filled, "active charging")
check(Battery(telemetry, status: unplugged).bolt == .none && Battery(telemetry, status: unplugged).input == 0,
      "disconnect clears the bolt and adapter input")
check(Battery(telemetry, status: nil).level == 5, "registry fallback")
check(Optional<Double>.none.show("W") == "–" && Optional(0.0).show("W") == "0W", "unknown and zero")
check(Optional(Double.nan).celsiusText == "–" && Optional(Double.infinity).show() == "–", "missing measurements")
check(3500.0.formatted(SensorFormat.number(0).locale(Locale(identifier: "ko_KR"))) == "3500", "no grouped RPM digits")
check(12.2.formatted(SensorFormat.number(1).locale(Locale(identifier: "de_DE"))) == "12,2", "localized decimal separator")
let topology = CPUUsage.groups()
if Hardware.supportsFanControl(Hardware.model) {
    check(topology.filter { $0.value == .efficiency }.keys.sorted() == Array(0...5), "M5 efficiency cluster mapping")
    check(topology.filter { $0.value == .superCore }.keys.sorted() == Array(6...9), "M5 super cluster mapping")
}
let testMapping: [Int:CoreGroup] = [0:.superCore, 1:.efficiency, 2:.efficiency]
let oldTicks = [CPUTicks(busy: .max-9, idle: 0), CPUTicks(busy: 20, idle: 0), CPUTicks(busy: 0, idle: 0)]
let newTicks = [CPUTicks(busy: 70, idle: 20), CPUTicks(busy: 80, idle: 40), CPUTicks(busy: 10, idle: 90)]
let split = CPUUsage.delta(oldTicks, newTicks, groups: testMapping)
check(split.total == 50, "CPU total weights all cores equally for equal tick intervals")
check(CPUUsage.delta(oldTicks, newTicks, groups: [:]).total == 50, "total independent of cluster discovery")
check(split.efficiency == 35 && split.superCore == 80, "independent cluster rates and wrapping counters")
check(CPUUsage.delta(newTicks, newTicks, groups: testMapping).superCore == nil, "no time delta")
check(CPUUsage.delta([], newTicks, groups: testMapping).efficiency == nil, "wait for baseline")
check(CPUUsage.delta(oldTicks, newTicks, groups: [0:.superCore]).efficiency == nil, "no fabricated group")
check(SensorTile.Kind.allCases == [.cpu, .gpu, .memory], "three sensor tiles")
var memorySample = Sample()
memorySample.used = 12.2
memorySample.total = 16
check(SensorTile(kind: .memory, sample: memorySample).memoryText == "12.2/16.0 GB", "RAM capacity uses consistent precision")
memorySample.cpu = 43.2
memorySample.gpu = 44.1
memorySample.cpuUsage = split
let summaryTile = SensorTile(kind: .cpu, sample: memorySample)
check(summaryTile.usage == 50 && summaryTile.caption == "43.2°C", "default CPU total and temperature")
check(SensorTile(kind: .cpu, sample: memorySample, showsCoreGroups: true).caption == nil, "split CPU has no temperature")
check(SensorTile(kind: .gpu, sample: memorySample).caption == "44.1°C", "GPU temperature below gauge")
let reader = Reader()
_ = reader.read()
// Use the shortest production interval so the Mach CPU counters can advance.
Thread.sleep(forTimeInterval: 1)
let s = reader.read()
print(Hardware.model, "CPU",s.cpu.show("°"),"E",s.cpuUsage.efficiency.show("%"),"S",s.cpuUsage.superCore.show("%"),"GPU",s.gpu.show("°"),s.gpuLoad.show("%"),"FAN",s.rpm.show("rpm"),s.modeText,"RAM",s.used.show(" GB",digits:1),"PWR",s.system.show(" W",digits:1),"BAT",s.battery.watts.show(" W",digits:1))
if Hardware.supportsFanControl(Hardware.model) {
    check(BatteryStatus.current() != nil && s.battery.level != nil, "IOPowerSources internal battery")
    check(SMC.shared.compatibleFanKeys(), "M5 fan key types")
    check(s.cpu != nil && s.gpu != nil && s.cpuUsage.total != nil && s.cpuUsage.efficiency != nil && s.cpuUsage.superCore != nil && s.gpuLoad != nil, "live temperatures and utilization")
    check(s.rpm != nil && s.high != nil && s.low != nil && s.mode != nil, "live fan")
    check(s.system != nil && s.battery.watts != nil && s.used != nil, "live power and memory")
}
for scope in [SensorScope.menuCPU, .menuGPU] {
    let lightweight = reader.read(status: paused, scope: scope)
    check(lightweight.cpuUsage.total == nil && lightweight.gpuLoad == nil && lightweight.used == nil &&
          lightweight.system == nil && lightweight.battery.watts == nil && lightweight.mode == nil &&
          lightweight.low == nil && lightweight.target == nil, "skip dashboard-only sensors")
    check(lightweight.battery.level == 80 && lightweight.battery.bolt == .outline, "battery status without wattage")
    if Hardware.supportsFanControl(Hardware.model) {
        check((lightweight.cpu != nil) == scope.cpu && (lightweight.gpu != nil) == scope.gpu &&
              lightweight.fanPercent != nil, "only the selected temperature group and fan")
    }
}
func checkDisplayCache() {
    var display = DisplaySensors()
    var missing = Set(["Tp08", "Tg0U"])
    var calls = [String]()
    var rpm: Double? = 0
    var maximum: Double? = 6550
    var valid = false
    func read(_ scope: SensorScope, _ time: TimeInterval) -> Sample {
        calls.removeAll()
        return display.sample(scope: scope, now: time) { key in
            calls.append(key)
            if key == Hardware.Key.fanSpeed { return (rpm, false) }
            if key == Hardware.Key.fanMaximum { return (maximum, false) }
            if missing.contains(key) { return (nil, true) }
            if !valid {
                if key == "Tp04" { return (nil, false) }
                if key == "Tp00" { return (0, false) }
                if key == "Tp0C" { return (.nan, false) }
            }
            return (40, false)
        }
    }
    let first = read(.menuCPU, 0)
    check(first.cpu == 40 && first.fanPercent == 0 && calls.count == 20, "initial display probe")
    valid = true
    let next = read(.menuCPU, 1)
    check(!calls.contains("Tp08") && calls.contains("Tp04") && calls.contains("Tp00") && calls.contains("Tp0C"),
          "cache only confirmed missing keys, retry invalid and transient readings")
    check(!calls.contains(Hardware.Key.fanMaximum) && calls.contains(Hardware.Key.fanSpeed) && next.high == 6550, "stopped menu reuses valid limit")
    _ = read(.menuGPU, 2)
    check(calls.contains("Tg0U") && !calls.contains("Tp00"), "GPU discovery is independent and lazy")
    _ = read(.menuGPU, 3)
    check(!calls.contains("Tg0U"), "GPU cache")
    maximum = 6000
    rpm = 3000
    check(read(.menuCPU, 4).fanPercent == 50 && calls.contains(Hardware.Key.fanMaximum), "spin-up rereads the limit")
    rpm = 0
    maximum = 6200
    check(read(.overview, 5).high == 6200 && calls.contains(Hardware.Key.fanMaximum), "overview never uses cached fan limit")
    rpm = nil
    maximum = nil
    check(read(.menuCPU, 6).fanPercent == nil && calls.contains(Hardware.Key.fanMaximum), "missing RPM cannot reuse a maximum")
    rpm = 0
    maximum = 0
    check(read(.menuCPU, 7).high == nil, "invalid limit not cached")
    maximum = 6550
    check(read(.menuCPU, 8).high == 6550 && calls.contains(Hardware.Key.fanMaximum), "retry previously missing maximum")
    missing = []
    _ = read(.menuCPU, 59)
    check(!calls.contains("Tp08"), "avoid probing missing keys before expiry")
    _ = read(.menuCPU, 60)
    check(calls.contains("Tp08") && calls.contains(Hardware.Key.fanMaximum), "expire both caches after 60 seconds")
    _ = read(.overview, 61)
    check(calls.contains("Tp08") && calls.contains("Tg0U"), "recovered CPU and GPU keys remain available")
    missing = Set(Hardware.cpuKeys)
    check(read(.menuCPU, 62).cpu == nil, "unavailable temperature is not zero")
    missing = []
    display = DisplaySensors()
    check(read(.menuCPU, 63).cpu == 40 && calls.count == 20, "wake forces fresh discovery")
}
checkDisplayCache()
check(MenuTemperature.allCases == [.cpu,.gpu], "CPU and GPU are the only temperature choices")
let tap = MouseTap()
check(tap.wheelStep == 3, "shared three-line wheel step")
check(!tap.isActive, "tap stays inactive in tests")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
for width: CGFloat in [348, 378] {
    let row = HStack(spacing: SensorTile.gap) {
        ForEach(SensorTile.Kind.allCases, id: \.self) { SensorTile(kind: $0, sample: memorySample) }
    }.frame(width: width).fixedSize(horizontal: false, vertical: true)
    let size = NSHostingView(rootView: row).fittingSize
    check(size.width == width && size.height == (width - 2 * SensorTile.gap) / 3, "square tiles fit available width")
}
func checkMenuUpdates() {
    let output = MenuBarOutput()
    let cpu = MenuConfiguration()
    let gpu = MenuConfiguration(temperature: .gpu)
    var reading = Sample()
    reading.cpu = 39.12
    reading.gpu = 39.1
    reading.rpm = 2000
    reading.high = 4000
    reading.battery = Battery(status: paused)
    check(output.update(reading, configuration: cpu), "publish the first status image")
    let first = output.image
    reading.cpu = 39.18
    reading.rpm = 2001
    reading.gpuLoad = 91
    check(!output.update(reading, configuration: cpu) && output.image === first, "skip unchanged menu pixels")
    check(!output.update(reading, configuration: gpu) && output.image === first && output.details.contains("GPU 온도"),
          "same displayed temperature changes only the description")
    reading.battery.watts = -1.5
    check(!output.update(reading, configuration: gpu) && output.image === first && output.details.contains("방전 중"),
          "battery state can change without a new icon")
    reading.battery = Battery(status: charged)
    check(output.update(reading, configuration: gpu) && output.image !== first, "bolt change redraws immediately")
    let hidden = MenuConfiguration(temperature: .gpu, battery: nil)
    check(output.update(reading, configuration: hidden), "hide the battery")
    reading.battery = Battery(status: unplugged)
    check(!output.update(reading, configuration: hidden) && !output.details.contains("배터리"), "ignore hidden battery updates")
    reading.gpu = 39.5
    check(output.update(reading, configuration: hidden) && output.details.contains("40°"), "no delay crossing a rounding boundary")
    reading.gpu = 40.5
    check(!output.update(reading, configuration: hidden), "half-to-even matches displayed precision")
    reading.gpu = nil
    check(output.update(reading, configuration: hidden) && output.details.contains("GPU 온도 –"), "do not substitute CPU for missing GPU")
    reading.gpu = .nan
    check(!output.update(reading, configuration: hidden), "non-finite and missing both display a dash")
}
checkMenuUpdates()
let loginService = FakeRegistration()
var loginPrompts = 0
let model = Monitor(fan: fakeClient, loginService: loginService, openLoginSettings: { loginPrompts += 1 })
model.refreshLogin()
check(!model.login && model.loginStatus == .notRegistered, "login starts off")
model.setLogin(true)
check(model.loginStatus == .requiresApproval && loginPrompts == 1, "login is awaiting approval")
model.setLogin(true)
check(loginService.registrations == 1 && loginPrompts == 2, "approval opens settings without reregistering")
model.setLogin(false)
check(loginService.status == .notRegistered && !model.login, "remove a pending login item")
loginService.status = .enabled
model.refreshLogin()
check(model.login && model.loginStatus == .enabled, "reflect approval in system settings")
loginService.status = .requiresApproval
model.refreshLogin()
check(model.loginStatus == .requiresApproval && loginPrompts == 2, "revoked approval is visible without prompting")
loginService.status = .notRegistered
model.refreshLogin()
let savedInterval = model.interval
model.interval = 10
model.powerSourceChanged(unplugged)
model.powerSourceChanged(charged)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
check(model.menu.sample.battery.bolt == .filled && model.menu.sample.battery.level == 80, "latest power event wins during a sensor read")
model.powerSourceChanged(paused)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
check(model.menu.sample.battery.bolt == .outline, "power events bypass the ten-second timer")
model.powerSourceChanged(BatteryStatus.current())
check(model.scope == .menuCPU && model.sample.cpu == nil, "hidden dashboard not published")
model.configureMenu(MenuConfiguration(temperature: .gpu))
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
check(model.scope == .menuGPU && model.menu.sample.cpu == nil, "menu GPU selection applies without waiting for timer")
model.showPopup()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.65))
check(model.scope == .overview && model.popupVisible, "open dashboard overrides menu-only sensor reads")
if Hardware.supportsFanControl(Hardware.model) {
    check(model.sample.cpuUsage.total != nil && model.sample.system != nil && model.sample.used != nil,
          "active dashboard primes CPU and power even with a ten-second interval")
}
model.selectPage(.settings)
check(model.scope == .menuGPU, "settings uses menu-only reads")
model.selectPage(.home)
model.hidePopup()
check(!model.popupVisible && model.scope == .menuGPU, "dismissal restores selected sensors")
model.configureMenu(MenuConfiguration())
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
model.setScreensAsleep(true)
let beforeSleep = model.menu.sample
model.powerSourceChanged(beforeSleep.battery.bolt == .filled ? unplugged : charged)
model.tick()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
check(MenuPixels(model.menu.sample, configuration: MenuConfiguration()) == MenuPixels(beforeSleep, configuration: MenuConfiguration()), "screen sleep suspends sensor reads")
model.setScreensAsleep(false)
model.interval = savedInterval
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
func renderMenu(_ image: NSImage, name: String, scale: Int = 3) throws -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((image.size.width * CGFloat(scale)).rounded(.up)), pixelsHigh:22*scale,
        bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false, colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    let rect = NSRect(origin: .zero, size: image.size)
    image.draw(at:.zero,from:.zero,operation:.sourceOver,fraction:1)
    // Use template coverage, just as NSStatusBarButton does, regardless of source color.
    NSColor.black.setFill()
    rect.fill(using: .sourceIn)
    NSColor.white.setFill()
    rect.fill(using: .destinationOver)
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using:.png,properties:[:])!
    try data.write(to:URL(fileURLWithPath:".build/\(name).png"))
    return data
}
check(StatusArt.batteryIcon(s.battery).size == NSSize(width: 26, height: 12), "common menu icon envelope")
check(StatusArt.bodyWidth == 23, "measured shell width")
check(StatusArt.boltSize == NSSize(width: 5, height: 8), "measured bolt size")
var seen = Set<Data>()
for (name, plugged, charging, bolt) in [("unplugged",false,false,Battery.Bolt.none),
                                       ("paused",true,false,.outline), ("charging",true,true,.filled)] {
    var fixture = s
    fixture.battery = Battery(["CurrentCapacity":80,"ExternalConnected":plugged,"IsCharging":charging])
    check(fixture.battery.bolt == bolt, "power state " + name)
    let image = StatusArt.image([.cpu,.fan,.battery],fixture)
    seen.insert(try renderMenu(image,name:name))
    for level in [0, 9, 50, 80, 100] {
        fixture.battery.level = level
        let inside = StatusArt.image([.battery], fixture)
        check(inside.size.width == 28, "constant inside battery width")
        _ = try renderMenu(inside, name: "inside-\(name)-\(level)")
        if level == 80 || level == 100 {
            let data = try renderMenu(inside, name: "retina-\(name)-\(level)", scale: 2)
            if level == 80 && plugged, let bitmap = NSBitmapImageRep(data: data) {
                // Compare visible bounds, not the padded image or typographic point size.
                func bounds(_ xs: Range<Int>, _ ys: Range<Int>, ink: Bool) -> CGRect {
                    var rect = CGRect.null
                    for y in ys {
                        for x in xs {
                            let white = bitmap.colorAt(x: x+2, y: y+10)!.usingColorSpace(.sRGB)!.greenComponent
                            if ink ? white > (x >= 36 ? 0.71 : 0.45) : white < 0.7 {
                                rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
                            }
                        }
                    }
                    return rect
                }
                check(bounds(0..<52,0..<24,ink:false) == CGRect(x:0,y:0,width:51,height:24), "retina battery silhouette")
                check(bounds(4..<31,3..<21,ink:true) == CGRect(x:6,y:4,width:24,height:15), "retina 80 ink bounds")
                let badge = bounds(31..<43,3..<21,ink:true)
                check(badge == CGRect(x:31,y:5,width:10,height:14), "retina bolt ink bounds")
            }
        }
    }
    for scale in [1,2] {
        let png = try renderMenu(image, name: name + "-\(scale)x", scale: scale)
        check(NSBitmapImageRep(data: png)?.pixelsHigh == 22 * scale, "battery scale \(scale)x")
    }
}
check(seen.count == 3, "distinct battery icon states")
check(StatusArt.sensorFont == NSFont.systemFont(ofSize: 10, weight: .light), "Stats proportional light font")
let license = URL(fileURLWithPath: "/test/Mori.app/Contents/Resources/Licenses.txt")
let credits = AboutPanel.credits(for: license)
check(credits.string == "오픈소스 라이선스", "about credits only show licenses")
check(credits.attribute(.link, at: 0, effectiveRange: nil) as? URL == license, "license link targets the local document")

let domain = "Mori.DisplayTests." + UUID().uuidString
let displayStore = UserDefaults(suiteName: domain)!
defer { displayStore.removePersistentDomain(forName: domain) }
let fresh = MenuBarPreferences(store: displayStore)
check(fresh.menuTemperature == .cpu && fresh.batteryPlacement == .right, "new display defaults")
displayStore.set(["cpu", "fan"], forKey: "metrics")
check(MenuBarPreferences(store: displayStore).batteryPlacement == nil, "legacy metrics preserve a hidden battery")
displayStore.set(true, forKey: "showBattery")
displayStore.set("왼쪽", forKey: "batteryPosition")
displayStore.set("higher", forKey: "menuTemperature")
let preferences = MenuBarPreferences(store: displayStore)
check(preferences.batteryPlacement == .left && preferences.menuTemperature == .cpu &&
      displayStore.string(forKey: "menuTemperature") == "cpu", "migrate the removed temperature choice without touching battery settings")
let output = MenuBarOutput()
var positions = Set<Data>()
for side in BatteryPosition.allCases {
    preferences.batteryPosition = side
    output.update(s, configuration: preferences.configuration)
    check((side == .left ? preferences.configuration.orderedMetrics.first : preferences.configuration.orderedMetrics.last) == .battery, "battery edge")
    positions.insert(try renderMenu(output.image,name:side == .left ? "menu-left" : "menu-right"))
}
check(positions.count == 2, "distinct edge renderings")
check(StatusArt.image([.battery], s).size.width == 28, "battery only has no extra stacked column")
var fixture = s
fixture.cpu = 35
fixture.gpu = 78
fixture.rpm = 0
fixture.high = 6550
fixture.battery = Battery(["CurrentCapacity":80, "ExternalConnected":true, "IsCharging":false])
preferences.menuTemperature = .cpu
output.update(fixture, configuration: preferences.configuration)
check(preferences.configuration.orderedMetrics == [.cpu,.fan,.battery], "compact CPU top and fan bottom")
let compactWidth = output.image.size.width
check(compactWidth == 51.5, "tight fixed stack and battery spacing")
let cpuArt = try renderMenu(output.image, name:"two-lines",scale:2)
// Stats 3.1.3 at 2×: 35° and 0% occupy 15 pixels each with three blank scanlines.
if let bitmap = NSBitmapImageRep(data: cpuArt) {
    func inkBounds(_ rows: Range<Int>) -> CGRect {
        var bounds = CGRect.null
        for y in rows {
            for x in 0..<50 where bitmap.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!.greenComponent < 0.5 {
                bounds = bounds.union(CGRect(x:x, y:y, width:1, height:1))
            }
        }
        return bounds
    }
    let top = inkBounds(0..<22), bottom = inkBounds(22..<44)
    let columns = (0..<bitmap.pixelsWide).filter { x in
        (0..<bitmap.pixelsHigh).contains { y in
            bitmap.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!.greenComponent < 0.65
        }
    }
    print("2x visible sensor and battery edges",columns.first ?? -1,columns.last ?? -1, bitmap.pixelsWide)
    check(bitmap.pixelsWide == 103 && columns.first == 0 && columns.last == 101, "2x menu matches the native 20 and 21 pixel side insets")
    check(top.height == 15 && bottom.height == 15, "Stats two-row ink heights")
    check(bottom.minY - top.minY == 18 && bottom.minY - top.maxY == 3, "Stats two-row pitch and clear space")
    check(abs(top.midX - 16.5) <= 1 && abs(bottom.midX - 16.5) <= 1 && abs(top.midX - bottom.midX) <= 1,
          "temperature and fan readings centered on the same column")
} else { check(false, "sensor rendering missing") }
preferences.menuTemperature = .gpu
output.update(fixture, configuration: preferences.configuration)
check(preferences.configuration.orderedMetrics == [.gpu,.fan,.battery], "compact GPU top")
let gpuArt = try renderMenu(output.image, name:"two-lines-gpu",scale:2)
check(cpuArt != gpuArt, "selection changes the rendered reading")
check(displayStore.string(forKey:"menuTemperature") == "gpu", "GPU selection saved")
preferences.menuTemperature = .cpu
fixture.cpu = 100
fixture.rpm = 6550
output.update(fixture, configuration: preferences.configuration)
check(preferences.configuration.orderedMetrics.first == .cpu && output.image.size.width == compactWidth, "CPU and steady width at 100 percent")
_ = try renderMenu(output.image,name:"two-lines-max",scale:2)
fixture.cpu = nil
check(MenuTemperature.cpu.metric.display(fixture).1 == "–", "no GPU fallback")
fixture.gpu = nil
fixture.cpu = 45
check(MenuTemperature.gpu.metric.display(fixture).1 == "–", "no CPU fallback")
fixture.cpu = 100
preferences.batteryPlacement = .left
output.update(fixture, configuration: preferences.configuration)
check(preferences.configuration.orderedMetrics == [.battery,.cpu,.fan], "compact left battery")
_ = try renderMenu(output.image, name:"two-lines-left-max",scale:2)
preferences.batteryPlacement = nil
output.update(fixture, configuration: preferences.configuration)
check(!preferences.showBattery && preferences.batteryPlacement == nil && preferences.batteryPosition == .left,
      "off preserves the last battery position")
for scale in [1,2] {
    let png = try renderMenu(output.image,name:"max-solo-\(scale)",scale:scale)
    let bitmap = NSBitmapImageRep(data:png)!
    let clearEdges = [0,bitmap.pixelsWide-1].allSatisfy { x in
        (0..<bitmap.pixelsHigh).allSatisfy { y in
            bitmap.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!.greenComponent > 0.98
        }
    }
    check(clearEdges, "100 percent leaves both image edges clear at \(scale)x")
}
check(preferences.configuration.orderedMetrics == [.cpu,.fan] && output.image.size.width == 28, "compact without battery")
preferences.batteryPlacement = .right
check(preferences.showBattery && preferences.batteryPlacement == .right &&
      displayStore.string(forKey: "batteryPosition") == BatteryPosition.right.rawValue &&
      displayStore.bool(forKey: "showBattery"), "selecting a side reuses saved battery preferences")
preferences.menuTemperature = .gpu
let restored = MenuBarPreferences(store: displayStore)
check(restored.menuTemperature == .gpu && restored.batteryPlacement == .right, "AppStorage survives relaunch")
let startup = MenuBarOutput(configuration: restored.configuration)
check(startup.details.contains("GPU 온도") && !startup.details.contains("CPU 온도"), "first frame honors GPU selection")
preferences.menuTemperature = .cpu
output.update(s, configuration: preferences.configuration)
_ = try renderMenu(output.image,name:"status",scale:2)
print("Scroll settings:",model.scroll.wheelStep,"lines, conflict:",model.scroll.conflict,"active:",model.scroll.running)
for diameter: CGFloat in [35, 52] {
    for value: Double? in [nil, 0, 100] {
        let ring = NSHostingView(rootView: UsageGauge(label: "CPU", load: value, tint: mint, diameter: diameter))
        check(ring.fittingSize == CGSize(width: diameter, height: diameter), "system ring fits sensor tile")
    }
}
let statusButton = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 68, height: 22))
let container = NSView()
check(StatusInteraction.button(in: container) == nil, "dashboard clicks stay with SwiftUI")
container.addSubview(statusButton)
check(StatusInteraction.button(in: container) === statusButton, "locate the native status button")
let cache = StatusButtonCache()
let cacheWindow = NSWindow(contentRect: statusButton.frame, styleMask: .borderless, backing: .buffered, defer: false)
cacheWindow.contentView = container
var scans = 0
func scan() -> [NSWindow] { scans += 1; return [cacheWindow] }
check(cache.resolve(in: scan()).first === statusButton && scans == 1, "initial tooltip discovery")
check(cache.resolve(in: scan()).first === statusButton && scans == 1, "reuse attached status button")
cache.invalidate()
check(cache.resolve(in: scan()).first === statusButton && scans == 2, "rescan when screens change")
statusButton.removeFromSuperview()
check(cache.resolve(in: scan()).isEmpty && scans == 3, "discard detached buttons")
check(output.details.contains("CPU 온도") && output.details.contains("배터리 잔량"), "status accessibility description")
preferences.batteryPlacement = nil
output.update(s, configuration: preferences.configuration)
check(!output.details.contains("배터리 잔량"), "status description updates with the configured metrics")
preferences.batteryPlacement = .right
let initialReversal = model.scroll.enabled
let scrollButton = ScrollToggle(scroll: model.scroll)
let initialHint = scrollButton.hint
let contextMenu = StatusInteraction.makeContextMenu(scroll: model.scroll)
check(contextMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["스크롤 반전", "Mori 종료"], "scroll and quit in context menu")
check(contextMenu.items.last?.action == #selector(NSApplication.terminate(_:)), "quit action retained")
check(contextMenu.items[0].state == (initialReversal ? .on : .off), "checkmark reflects current setting")
contextMenu.performActionForItem(at: 0)
check(scrollButton.hint != initialHint && scrollButton.hint.hasSuffix(initialReversal ? "켜기" : "끄기"),
      "scroll tooltip updates with the shared toggle and describes the next action")
check(model.scroll.enabled != initialReversal && contextMenu.items[0].state == (initialReversal ? .off : .on), "context action updates shared scroll setting")
check(UserDefaults.standard.bool(forKey: "reverseEnabled") == model.scroll.enabled, "context setting persists")
let reopenedMenu = StatusInteraction.makeContextMenu(scroll: model.scroll)
check(reopenedMenu.items[0].state == contextMenu.items[0].state, "checkmark survives reopening")
reopenedMenu.performActionForItem(at: 0)
check(model.scroll.enabled == initialReversal, "second action restores initial scroll setting")
for (type, flags, expected): (NSEvent.EventType, NSEvent.ModifierFlags, Bool) in [
    (.rightMouseDown, [], true), (.leftMouseDown, [.control], true),
    (.leftMouseDown, [], false), (.rightMouseUp, [], false)
] {
    let event = NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags,
                                  timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                                  clickCount: 1, pressure: 1)!
    check(StatusInteraction.isSecondary(event) == expected, "only secondary mouse-down opens the menu")
}
check(Page.allCases == [.home, .settings], "fan settings are inline")
check(PopupLayout.height(page: .settings, manual: true) == PopupLayout.size.height &&
      PopupLayout.height(page: .settings, manual: false) == PopupLayout.height(page: .home, manual: false),
      "settings matches the standard dashboard size in either fan mode")
check(PopupLayout.height(page: .home, manual: true) == 452, "expand for the manual slider")
check(PopupLayout.fittedHeight(452, in: CGRect(x: -1280, y: 0, width: 1280, height: 440)) == 430,
      "short displays keep all rows reachable by scrolling")
check(PopupLayout.fittedHeight(418, in: .infinite) == 418, "use ideal size until the window is attached")
model.finish()
for (page,name,manual) in [(Page.home,"home",false),(.settings,"settings",false),(.home,"cpu-groups",false),(.home,"tiles-full",false),(.home,"cpu-groups-full",false),(.home,"manual",true)] {
    if name == "tiles-full" || name == "cpu-groups-full" {
        model.sample.cpu = 100
        model.sample.gpu = 100
        model.sample.cpuUsage = CPUUsage(total:100, efficiency:100, superCore:100)
        model.sample.gpuLoad = 100
        model.sample.used = model.sample.total
    }
    if manual {
        model.sample = s
        model.sample.rpm = 3500
        model.sample.mode = 1
        model.sample.target = 3500
        model.fan.active = 3500
    }
    let height = PopupLayout.height(page:page, manual:manual)
    let root = Dashboard(model: model, page: page, showsCoreGroups: name.hasPrefix("cpu-groups"), availableHeight:height).background(Color(nsColor: .windowBackgroundColor))
    let view = NSHostingView(rootView:root)
    let frame = NSRect(x:0,y:0,width: PopupLayout.size.width,height:height)
    let window = NSWindow(contentRect:frame,styleMask:[.borderless],backing:.buffered,defer:false)
    window.contentView = view
    window.appearance = NSAppearance(named:.darkAqua)
    view.frame = frame
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until:Date(timeIntervalSinceNow:0.08))
    if manual {
        check(model.sample.rpm == 3500 && model.fan.active == 3500, "manual preview remains isolated from live readings")
    }
    let bitmap = view.bitmapImageRepForCachingDisplay(in:frame)!
    view.cacheDisplay(in:frame,to:bitmap)
    try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/\(name).png"))
}
model.finish()
let extra = NSHostingView(rootView: PopupContent(model: model))
check(extra.fittingSize == PopupLayout.size, "MenuBarExtra content requests the standard dashboard size")
check(!model.fan.busy && model.fan.active == 0, "creating popup never writes a fan target")
model.finish()
print("Passed",checks,"checks")
