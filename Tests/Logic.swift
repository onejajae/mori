import SwiftUI
import ServiceManagement
import IOKit.ps

@MainActor extension Checks {
    func logic() {
        run("fan limits and lease") {
            let policy = try require(FanPolicy(minimum: 2317, maximum: 6550), "fan policy")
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
            var lease = Lease()
            let owner = UUID()
            lease.renew(owner, 0)
            check(!lease.valid(UUID(), 2) && lease.valid(owner, 11), "owner")
            check(!lease.valid(owner, 12), "watchdog")
        }
        run("XPC status codes") {
            check(FanReply(rawCode: 0, detail: nil).errorMessage == nil, "explicit success")
            check(FanReply(rawCode: 999, detail: nil).errorMessage != nil, "fail closed on unknown status")
            check(FanReply(.targetFailed, detail: "F0Tg").errorMessage?.contains("F0Tg") == true, "preserve device detail")
            check(FanReply(.recoveryPending).errorMessage != FanReply(.targetFailed).errorMessage,
                  "distinguish pending recovery from confirmed restoration")
        }
        run("fan readback") {
            var readbacks: [Double?] = [0, nil, 0, 2317]
            check(FanReadback.wait(attempts: 6, delay: 0) {
                FanReadback.matches(mode: 1, target: readbacks.isEmpty ? nil : readbacks.removeFirst(), request: 2317)
            } && readbacks.isEmpty, "delayed target acknowledged after successful write")
            var pollCount = 0
            check(!FanReadback.wait(attempts: 3, delay: 0) {
                pollCount += 1
                return FanReadback.matches(mode: 1, target: 0, request: 2317)
            } && pollCount == 3, "persistent mismatch times out")
            check(!FanReadback.matches(mode: 0, target: 2317, request: 2317), "do not accept old automatic target")
        }
        run("fan controls") {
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
        }
        run("rotor motion") {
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
        }
        run("login approval") {
            let loginService = FakeRegistration()
            var loginPrompts = 0
            let item = LoginItem(service: loginService, openSettings: { loginPrompts += 1 })
            item.refresh()
            check(!item.enabled && item.status == .notRegistered, "login starts off")
            item.setEnabled(true)
            check(item.status == .requiresApproval && loginPrompts == 1, "login is awaiting approval")
            item.setEnabled(true)
            check(loginService.registrations == 1 && loginPrompts == 2, "approval opens settings without reregistering")
            item.setEnabled(false)
            check(loginService.status == .notRegistered && !item.enabled, "remove a pending login item")
            loginService.status = .enabled
            item.refresh()
            check(item.enabled && item.status == .enabled, "reflect approval in system settings")
            loginService.status = .requiresApproval
            item.refresh()
            check(item.status == .requiresApproval && loginPrompts == 2, "revoked approval is visible without prompting")
            loginService.status = .notRegistered
            item.refresh()
        }
        run("approval") {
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
        }
        run("battery power") {
            let b = Battery(["Voltage":12000,"InstantAmperage":2000,"ExternalConnected":true,
                             "PowerTelemetryData":["SystemPowerIn":42000,"SystemLoad":18000]])
            check(b.watts == 24 && b.input == 42 && b.load == 18, "charging")
            let d = Battery(["Voltage":12000,"Amperage":NSNumber(value:UInt64(bitPattern: -1000))])
            check(d.watts == -12 && d.chargeWatts == 0, "unsigned discharge")
            check(Battery().watts == nil, "missing battery")
        }
        run("battery snapshots") {
            let paused = try require(source(), "paused battery")
            let charged = try require(source([kIOPSIsChargingKey: true]), "charging battery")
            let unplugged = try require(source([kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue]), "unplugged battery")
            check(paused.level == 80 && paused.plugged && !paused.charging, "capacity is relative to maximum")
            check(source([kIOPSTypeKey: "UPS"]) == nil && source([kIOPSIsPresentKey: false]) == nil, "only present internal batteries")
            check(source([kIOPSMaxCapacityKey: 0]) == nil && source([kIOPSCurrentCapacityKey: -1]) == nil,
                  "reject incomplete power snapshots")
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
        }
        run("formats") {
            check(Optional<Double>.none.show("W") == "–" && Optional(0.0).show("W") == "0W", "unknown and zero")
            check(Optional(Double.nan).celsiusText == "–" && Optional(Double.infinity).show() == "–", "missing measurements")
            check(3500.0.formatted(SensorFormat.number(0).locale(Locale(identifier: "ko_KR"))) == "3500", "no grouped RPM digits")
            check(12.2.formatted(SensorFormat.number(1).locale(Locale(identifier: "de_DE"))) == "12,2", "localized decimal separator")
        }
        run("core utilization") {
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
        }
        run("tile values") {
            check(SensorTile.Kind.allCases == [.cpu, .gpu, .memory], "three sensor tiles")
            var memorySample = Sample()
            memorySample.used = 12.2
            memorySample.total = 16
            check(SensorTile(kind: .memory, sample: memorySample).memoryText == 12.2.formatted(SensorFormat.number(1)) + "/" + 16.0.formatted(SensorFormat.number(1)) + " GB", "RAM capacity uses consistent precision")
            memorySample.cpu = 43.2
            memorySample.gpu = 44.1
            memorySample.cpuUsage = CPUUsage(total: 50, efficiency: 35, superCore: 80)
            let summaryTile = SensorTile(kind: .cpu, sample: memorySample)
            check(summaryTile.usage == 50 && summaryTile.caption == memorySample.cpu.celsiusText, "default CPU total and temperature")
            check(SensorTile(kind: .cpu, sample: memorySample, showsCoreGroups: true).caption == nil, "split CPU has no temperature")
            check(SensorTile(kind: .gpu, sample: memorySample).caption == memorySample.gpu.celsiusText, "GPU temperature below gauge")
        }
        for first in [SamplingState.Sleep.display, .system] {
            run("overlapping sleep and wake") {
                let second: SamplingState.Sleep = first == .system ? .display : .system
                var state = SamplingState.running
                state.set(first, asleep: true)
                state.set(second, asleep: true)
                state.set(first, asleep: false)
                state.set(first, asleep: false)
                check(state == .paused([second]), "a partial or duplicate wake does not resume sampling")
                state.set(second, asleep: false)
                check(state == .running, "resume after the last wake")
                state = .finished
                state.set(first, asleep: true)
                state.set(first, asleep: false)
                check(state == .finished, "finish is terminal")
            }
        }
        run("display sensor cache") {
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
        run("preferences") {
            try withStore { displayStore in
                check(MenuTemperature.allCases == [.cpu,.gpu], "CPU and GPU are the only temperature choices")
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
                preferences.batteryPlacement = .left
                preferences.batteryPlacement = nil
                check(!preferences.showBattery && preferences.batteryPlacement == nil && preferences.batteryPosition == .left,
                      "off preserves the last battery position")
                preferences.batteryPlacement = .right
                check(preferences.showBattery && preferences.batteryPlacement == .right &&
                      displayStore.string(forKey: "batteryPosition") == BatteryPosition.right.rawValue &&
                      displayStore.bool(forKey: "showBattery"), "selecting a side reuses saved battery preferences")
                preferences.menuTemperature = .gpu
                let restored = MenuBarPreferences(store: displayStore)
                check(restored.menuTemperature == .gpu && restored.batteryPlacement == .right, "AppStorage survives relaunch")
                check(displayStore.string(forKey:"menuTemperature") == "gpu", "GPU selection saved")
            }
        }
        for (old, side, key) in [("왼쪽", BatteryPosition.left, "left"), ("오른쪽", .right, "right")] {
            run("battery migration " + key) {
                try withStore { store in
                    store.set(old, forKey: "batteryPosition")
                    store.set(false, forKey: "showBattery")
                    let first = MenuBarPreferences(store: store)
                    check(first.batteryPlacement == nil && first.batteryPosition == side, "keep a hidden position")
                    check(store.string(forKey: "batteryPosition") == key, "persist a stable identifier")
                    first.showBattery = true
                    check(MenuBarPreferences(store: store).batteryPlacement == side, "read the migrated position")
                    check(side.label == old, "retain the Korean option label")
                }
            }
        }
        run("temperature selection") {
            var fixture = Sample()
            fixture.gpu = 78
            fixture.cpu = nil
            check(MenuTemperature.cpu.metric.display(fixture).1 == "–", "no GPU fallback")
            fixture.gpu = nil
            fixture.cpu = 45
            check(MenuTemperature.gpu.metric.display(fixture).1 == "–", "no CPU fallback")
        }
        run("popup layout") {
            check(Page.allCases == [.home, .settings], "fan settings are inline")
            check(PopupLayout.height(page: .settings, manual: true) == PopupLayout.size.height &&
                  PopupLayout.height(page: .settings, manual: false) == PopupLayout.height(page: .home, manual: false),
                  "settings matches the standard dashboard size in either fan mode")
            check(PopupLayout.height(page: .home, manual: true) == 452, "expand for the manual slider")
            check(PopupLayout.fittedHeight(452, in: CGRect(x: -1280, y: 0, width: 1280, height: 440)) == 430,
                  "short displays keep all rows reachable by scrolling")
            check(PopupLayout.fittedHeight(418, in: .infinite) == 418, "use ideal size until the window is attached")
        }
    }
}
