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

@MainActor extension Checks {
    private func scenario(_ name: String, interrupted: Bool = false,
                          _ body: (Controller, FakeFanDevice, UserDefaults, UUID) -> Void) {
        run(name) {
            try withStore { prefs in
                let hw = FakeFanDevice()
                let controller = Controller(device: hw, preferences: prefs, time: { hw.time })
                if interrupted { prefs.set(true, forKey: "MoriOwnsFan") }
                controller.start()
                defer { _ = controller.restore() }
                body(controller, hw, prefs, UUID())
            }
        }
    }

    func fan() {
        scenario("recover interrupted session", interrupted: true) { c, hw, prefs, _ in
            check(hw.restores == 1 && !prefs.bool(forKey:"MoriOwnsFan"), "recover interrupted session")
        }
        scenario("device eligibility") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            hw.model = "unknown"
            check(!apply(), "refuse unsupported hardware")
            hw.model = "Mac17,2"
            hw.thermalState = .serious
            check(!apply(), "respect thermal pressure independent of sensor readings")
            hw.thermalState = .nominal
            hw.readings["FNum"] = 2
            check(!apply(), "refuse a second fan")
        }
        scenario("ownership and expiry") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            hw.readings["F0md"] = 3
            check(apply() && hw.readings["F0Tg"] == 2317, "enter minimum")
            check(c.change(6550, by: UUID()).code == .otherSession, "reject concurrent client")
            hw.time += 7
            check(c.ping(owner) == .success, "renew")
            hw.time += 10
            c.check()
            check(hw.readings["F0md"] == 1, "keep renewed target")
            hw.time += 3
            c.check()
            check(hw.readings["F0md"] == 0, "restore on timeout")
        }
        scenario("manual range") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            hw.readings["F0md"] = 1
            check(!apply() && hw.readings["F0md"] == 1, "do not take over another app")
            hw.readings["F0md"] = 0
            check(!apply(-1) && hw.readings["F0md"] == 0, "reject obsolete curve")
            check(apply(3500) && hw.readings["F0Tg"] == 3500, "manual slider target")
            check(apply(4321) && hw.readings["F0Tg"] == 4321, "adjust manual speed")
            check(!apply(6551) && hw.readings["F0md"] == 0, "reject above maximum")
            check(!apply(2316) && hw.readings["F0md"] == 0, "reject below minimum")
            check(apply(6550) && hw.readings["F0Tg"] == 6550, "enter maximum")
            check(apply(2317) && hw.readings["F0Tg"] == 2317, "switch to minimum")
        }
        scenario("thermal override") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            check(apply(), "start thermal check")
            hw.heat = 82
            c.check()
            check(hw.readings["F0Tg"] == 6550, "raise speed")
            hw.heat = 65
            c.check()
            check(hw.readings["F0Tg"] == 2317, "restore selected speed when temperature falls")
            hw.heat = 90
            c.check()
            check(hw.readings["F0md"] == 0, "thermal fallback")
        }
        scenario("failed write and missing sensor") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            hw.failTarget = true
            let failed = c.change(2317, by: owner)
            check(failed == FanReply(.targetFailed, detail: hw.lastFanIssue) && hw.readings["F0md"] == 0, "partial write error and rollback")
            hw.failTarget = false
            check(apply(), "re-enter")
            hw.missing = true
            c.check()
            check(hw.readings["F0md"] == 0, "missing sensor fallback")
        }
        scenario("retry restoration") { c, hw, prefs, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            check(apply(), "recover sensor")
            hw.failRestore = true
            c.disconnect(owner)
            check(prefs.bool(forKey:"MoriOwnsFan") && hw.readings["F0md"] == 1, "retain recovery marker")
            hw.failRestore = false
            c.check()
            check(!prefs.bool(forKey:"MoriOwnsFan") && hw.readings["F0md"] == 0, "retry on disconnect")
            check(apply() && apply(0) && hw.readings["F0md"] == 0, "manual release")
        }
        scenario("adjustment at deadline") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            check(apply(3200), "start before deadline test")
            hw.time += 11.9
            check(apply(3300), "an in-time adjustment renews the lease")
            hw.time += 12
            check(c.change(3400, by: owner).code == .expired && hw.readings["F0md"] == 0 && hw.readings["F0Tg"] == 3300,
                  "an expired owner cannot adjust the fan before the next watchdog tick")
        }
        scenario("restore failure on timeout") { c, hw, prefs, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            check(apply(3200), "start before delayed request")
            hw.time += 12.1
            hw.failRestore = true
            check(c.change(3400, by: owner).code == .recoveryPending && prefs.bool(forKey: "MoriOwnsFan") && hw.readings["F0Tg"] == 3200,
                  "a late request preserves recovery state on restore failure")
            hw.failRestore = false
            c.check()
            check(hw.readings["F0md"] == 0 && !prefs.bool(forKey: "MoriOwnsFan"), "retry after expiry")
        }
        scenario("late release") { c, hw, _, owner in
            @MainActor func apply(_ value: Int = 2317) -> Bool { c.change(value, by: owner) == .success }
            check(apply(), "start before delayed release")
            hw.time += 12.1
            check(apply(0) && hw.readings["F0md"] == 0, "release is always permitted for the owner")
        }
        scenario("expired heartbeat") { c, hw, _, id in
            check(c.change(3200, by: id) == .success, "start before stale heartbeat")
            hw.time += FanContract.leaseDuration
            check(c.ping(id).code == .controlStopped && hw.readings["F0md"] == 0, "expired heartbeat cannot extend the lease")
        }
    }
}
