import Foundation

final class FakeFanDevice: FanDevice {
    var model = "Mac17,2"
    var time = 100.0
    var heat = 55.0
    var missing = false
    var thermalState = ProcessInfo.ThermalState.nominal
    var readings = ["F0Mn":2317.0,"F0Mx":6550,"FNum":1,"F0md":0,"F0Tg":0]
    var failTarget = false, failRestore = false
    var restores = 0
    let lastFanIssue = "F0Tg (SMC 0x01)"
    func getValue(_ key: String) -> Double? {
        if Hardware.cpuKeys.contains(key) { return heat }
        if Hardware.gpuKeys.contains(key) { return missing ? nil : heat }
        return readings[key]
    }
    func setManualTarget(_ value: Int) -> Bool {
        readings["F0md"] = 1
        if failTarget { return false }
        readings["F0Tg"] = Double(value)
        return true
    }
    func useSystemFan() -> Bool {
        restores += 1
        guard !failRestore else { return false }
        readings["F0md"] = 0
        return true
    }
}

@MainActor private struct FanScenario {
    let device = FakeFanDevice()
    let owner = UUID()
    let controller: Controller
    let store: UserDefaults

    init(store: UserDefaults) {
        self.store = store
        controller = Controller(device: device, preferences: store, time: { [device] in device.time })
    }

    // Model an explicit manual selection. XPC tests also cover adjustments
    // on an existing connection, which may never acquire a fresh lease.
    func apply(_ value: Int = 2317) -> Bool {
        controller.change(value, by: owner, mayAcquire: true) == .success
    }

    func adjust(_ value: Int) -> FanReply {
        controller.change(value, by: owner, mayAcquire: false)
    }
}

@MainActor extension Checks {
    private func scenario(_ name: String, interrupted: Bool = false, _ body: (FanScenario) -> Void) {
        run(name) {
            try withStore { store in
                let fan = FanScenario(store: store)
                if interrupted { store.set(true, forKey: "MoriOwnsFan") }
                fan.controller.start()
                defer { fan.controller.restore() }
                body(fan)
            }
        }
    }

    func fan() {
        scenario("recover interrupted session", interrupted: true) { fan in
            check(fan.device.restores == 1 && !fan.store.bool(forKey:"MoriOwnsFan"), "recover interrupted session")
        }
        scenario("device eligibility") { fan in
            fan.device.model = "unknown"
            check(!fan.apply(), "refuse unsupported hardware")
            fan.device.model = "Mac17,2"
            fan.device.thermalState = .serious
            check(!fan.apply(), "respect thermal pressure independent of sensor readings")
            fan.device.thermalState = .nominal
            fan.device.readings["FNum"] = 2
            check(!fan.apply(), "refuse a second fan")
        }
        scenario("ownership and expiry") { fan in
            fan.device.readings["F0md"] = 3
            check(fan.apply() && fan.device.readings["F0Tg"] == 2317, "enter minimum")
            check(fan.controller.change(6550, by: UUID(), mayAcquire: true).code == .otherSession, "reject concurrent client")
            fan.device.time += 7
            check(fan.controller.ping(fan.owner) == .success, "renew")
            fan.device.time += 10
            fan.controller.check()
            check(fan.device.readings["F0md"] == 1, "keep renewed target")
            fan.device.time += 3
            fan.controller.check()
            check(fan.device.readings["F0md"] == 0, "restore on timeout")
        }
        scenario("manual range") { fan in
            fan.device.readings["F0md"] = 1
            check(!fan.apply() && fan.device.readings["F0md"] == 1, "do not take over another app")
            fan.device.readings["F0md"] = 0
            check(!fan.apply(-1) && fan.device.readings["F0md"] == 0, "reject obsolete curve")
            check(fan.apply(3500) && fan.device.readings["F0Tg"] == 3500, "manual slider target")
            check(fan.adjust(4321) == .success && fan.device.readings["F0Tg"] == 4321, "adjust manual speed")
            check(!fan.apply(6551) && fan.device.readings["F0md"] == 0, "reject above maximum")
            check(!fan.apply(2316) && fan.device.readings["F0md"] == 0, "reject below minimum")
            check(fan.apply(6550) && fan.device.readings["F0Tg"] == 6550, "enter maximum")
            check(fan.apply(2317) && fan.device.readings["F0Tg"] == 2317, "switch to minimum")
        }
        scenario("thermal override") { fan in
            check(fan.apply(), "start thermal check")
            fan.device.heat = 82
            fan.controller.check()
            check(fan.device.readings["F0Tg"] == 6550, "raise speed")
            fan.device.heat = 65
            fan.controller.check()
            check(fan.device.readings["F0Tg"] == 2317, "restore selected speed when temperature falls")
            fan.device.heat = 90
            fan.controller.check()
            check(fan.device.readings["F0md"] == 0, "thermal fallback")
        }
        scenario("failed write and missing sensor") { fan in
            fan.device.failTarget = true
            let failed = fan.controller.change(2317, by: fan.owner, mayAcquire: true)
            check(failed == FanReply(.targetFailed, detail: fan.device.lastFanIssue) && fan.device.readings["F0md"] == 0, "partial write error and rollback")
            fan.device.failTarget = false
            check(fan.apply(), "re-enter")
            fan.device.missing = true
            fan.controller.check()
            check(fan.device.readings["F0md"] == 0, "missing sensor fallback")
        }
        scenario("retry restoration") { fan in
            check(fan.apply(), "recover sensor")
            fan.device.failRestore = true
            fan.controller.disconnect(fan.owner)
            check(fan.store.bool(forKey:"MoriOwnsFan") && fan.device.readings["F0md"] == 1, "retain recovery marker")
            fan.device.failRestore = false
            fan.controller.check()
            check(!fan.store.bool(forKey:"MoriOwnsFan") && fan.device.readings["F0md"] == 0, "retry on disconnect")
            check(fan.apply() && fan.apply(0) && fan.device.readings["F0md"] == 0, "manual release")
        }
        scenario("adjustment at deadline") { fan in
            check(fan.apply(3200), "start before deadline test")
            fan.device.time += 11.9
            check(fan.adjust(3300) == .success, "an in-time adjustment renews the lease")
            fan.device.time += 12
            check(fan.adjust(3400).code == .expired && fan.device.readings["F0md"] == 0 && fan.device.readings["F0Tg"] == 3300,
                  "an expired owner cannot adjust the fan before the next watchdog tick")
        }
        scenario("restore failure on timeout") { fan in
            check(fan.apply(3200), "start before delayed request")
            fan.device.time += 12.1
            fan.device.failRestore = true
            check(fan.adjust(3400).code == .recoveryPending && fan.store.bool(forKey: "MoriOwnsFan") && fan.device.readings["F0Tg"] == 3200,
                  "a late request preserves recovery state on restore failure")
            fan.device.failRestore = false
            fan.controller.check()
            check(fan.device.readings["F0md"] == 0 && !fan.store.bool(forKey: "MoriOwnsFan"), "retry after expiry")
        }
        scenario("late release") { fan in
            check(fan.apply(), "start before delayed release")
            fan.device.time += 12.1
            check(fan.adjust(0) == .success && fan.device.readings["F0md"] == 0, "release is always permitted for the owner")
        }
        scenario("expired heartbeat") { fan in
            check(fan.apply(3200), "start before stale heartbeat")
            fan.device.time += FanContract.leaseDuration
            check(fan.controller.ping(fan.owner).code == .controlStopped && fan.device.readings["F0md"] == 0, "expired heartbeat cannot extend the lease")
        }
    }
}
