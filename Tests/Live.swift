import SwiftUI
import ServiceManagement
import IOKit.ps

@MainActor extension Checks {
    func live() {
        run("core topology") {
            let topology = CPUUsage.groups()
            if Hardware.supportsFanControl(Hardware.model) {
                check(topology.filter { $0.value == .efficiency }.keys.sorted() == Array(0...5), "M5 efficiency cluster mapping")
                check(topology.filter { $0.value == .superCore }.keys.sorted() == Array(6...9), "M5 super cluster mapping")
            }
        }
        run("sensor readout") {
            let paused = try require(source(), "paused battery")
            let reader = Reader()
            _ = reader.read()
            // Use the shortest production interval so the Mach CPU counters can advance.
            Thread.sleep(forTimeInterval: 1)
            let s = reader.read()
            print(Hardware.model, "CPU",s.cpu.show("°"),"E",s.cpuUsage.efficiency.show("%"),"S",s.cpuUsage.superCore.show("%"),"GPU",s.gpu.show("°"),s.gpuLoad.show("%"),"FAN",s.rpm.show("rpm"),s.modeText,"RAM",s.used.show(" GB",digits:1),"PWR",s.system.show(" W",digits:1),"BAT",s.battery.watts.show(" W",digits:1))
            if Hardware.supportsFanControl(Hardware.model) {
                check(BatteryStatus.current() != nil && s.battery.level != nil, "IOPowerSources internal battery")
                let bus = SMCClient()
                check(bus.getValue(Hardware.Key.fanCount) == 1 && bus.getValue(Hardware.Key.fanTarget) != nil &&
                      FanMode(bus.getValue(Hardware.Key.fanMode)) != nil, "M5 fan key types")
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
        }
        run("workspace events") {
            try withMonitor { model in
                let center = NotificationCenter()
                model.start(workspaceNotifications: center)
                model.interval = 10
                model.fan.active = 3300
                center.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
                check(model.fan.active == 3300, "display sleep leaves manual control alone")
                center.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
                check(model.fan.active == 0, "system sleep releases control synchronously")
                model.configureMenu(MenuConfiguration(temperature: .gpu))
                center.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))
                check(model.menu.configuration.temperature == .cpu, "display still asleep after system wake")
                center.post(name: NSWorkspace.screensDidWakeNotification, object: NSWorkspace.shared)
                waitUntil { model.menu.configuration.temperature == .gpu }
                check(model.menu.configuration.temperature == .gpu, "resume on final wake notification")
                model.finish()
                model.configureMenu(MenuConfiguration(temperature: .cpu))
                center.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                check(model.menu.configuration.temperature == .gpu, "late notifications do not restart sampling")
            }
        }
        run("pending CPU baseline") {
            try withMonitor { model in
                model.interval = 10
                model.start(workspaceNotifications: NotificationCenter())
                model.showPopup()
                waitUntil { model.baselineRetry != nil }
                let first = try require(model.baselineRetry, "initial CPU retry")
                model.hidePopup()
                check(first.isCancelled && model.baselineRetry == nil, "dismiss cancels the old retry")
                model.showPopup()
                waitUntil { model.baselineRetry != nil }
                let second = try require(model.baselineRetry, "fresh retry after reopening")
                check(!second.isCancelled, "reopening schedules an independent retry")
                model.setSleep(.display, asleep: true)
                check(second.isCancelled && model.baselineRetry == nil, "display sleep cancels retry")
                model.setSleep(.display, asleep: false)
                waitUntil { model.baselineRetry != nil }
                let third = try require(model.baselineRetry, "new baseline on wake")
                model.finish()
                check(third.isCancelled && model.baselineRetry == nil, "finish cancels retry")
            }
        }
        run("periodic sensor updates") {
            try withMonitor { model in
                model.interval = 10
                model.start(workspaceNotifications: NotificationCenter())
                model.showPopup()
                waitUntil { model.sample.cpuUsage.total != nil }
                model.sample = Sample()
                model.interval = 1
                waitUntil { model.sample.used != nil }
                check(model.sample.used != nil, "interval change requests an immediate sample")
                model.sample = Sample()
                waitUntil { model.sample.used != nil }
                check(model.sample.used != nil, "changing interval replaces the ten-second schedule")
                model.setSleep(.display, asleep: true)
                model.sample = Sample()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.25))
                check(model.sample.used == nil, "display sleep suspends periodic updates")
                model.setSleep(.display, asleep: false)
                waitUntil { model.sample.cpuUsage.total != nil }
                check(model.sample.used != nil, "wake restarts sampling")
            }
        }
        run("sampling lifecycle") {
            try withMonitor { model in
                let paused = try require(source(), "paused battery")
                let charged = try require(source([kIOPSIsChargingKey: true]), "charging battery")
                let unplugged = try require(source([kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue]), "unplugged battery")
                model.start()
                model.interval = 10
                model.powerSourceChanged(unplugged)
                model.powerSourceChanged(charged)
                waitUntil { model.menu.sample.battery.bolt == .filled }
                check(model.menu.sample.battery.bolt == .filled && model.menu.sample.battery.level == 80, "latest power event wins during a sensor read")
                model.powerSourceChanged(paused)
                waitUntil { model.menu.sample.battery.bolt == .outline }
                check(model.menu.sample.battery.bolt == .outline, "power events bypass the ten-second timer")
                model.powerSourceChanged(BatteryStatus.current())
                check(model.scope == .menuCPU && model.sample.cpu == nil, "hidden dashboard not published")
                model.configureMenu(MenuConfiguration(temperature: .gpu))
                waitUntil { model.menu.configuration.temperature == .gpu }
                check(model.scope == .menuGPU && model.menu.sample.cpu == nil, "menu GPU selection applies without waiting for timer")
                model.showPopup()
                waitUntil { model.sample.cpuUsage.total != nil }
                check(model.scope == .overview && model.popupVisible, "open dashboard overrides menu-only sensor reads")
                if Hardware.supportsFanControl(Hardware.model) {
                    check(model.sample.cpuUsage.total != nil && model.sample.system != nil && model.sample.used != nil,
                          "active dashboard primes CPU and power even with a ten-second interval")
                }
                model.hidePopup()
                check(!model.popupVisible && model.scope == .menuGPU, "dismissal restores selected sensors")
                let contextMenu = SettingsMenu.make(for: model)
                check(!contextMenu.items.isEmpty && model.scope == .menuGPU, "context menu preserves lightweight sampling")
                model.showPopup()
                check(model.scope == .overview, "reopen the dashboard after using the context menu")
                model.hidePopup()
                model.configureMenu(MenuConfiguration())
                waitUntil { model.menu.configuration.temperature == .cpu }
                model.setSleep(.display, asleep: true)
                let beforeSleep = model.menu.sample
                model.powerSourceChanged(beforeSleep.battery.bolt == .filled ? unplugged : charged)
                model.tick()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
                check(MenuPixels(model.menu.sample, configuration: MenuConfiguration()) == MenuPixels(beforeSleep, configuration: MenuConfiguration()), "screen sleep suspends sensor reads")
                model.configureMenu(MenuConfiguration(temperature: .gpu))
                model.setSleep(.display, asleep: false)
                waitUntil { model.menu.configuration.temperature == .gpu }
                check(model.menu.configuration.temperature == .gpu, "wake refreshes the menu")
            }
        }
    }
}
