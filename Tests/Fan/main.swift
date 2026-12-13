import Foundation

final class FakeFanDevice: FanDevice {
    var model = "Mac17,2"
    var heat = 55.0
    var missing = false
    var thermalState = ProcessInfo.ThermalState.nominal
    var readings = ["F0Mn":2317.0,"F0Mx":6550,"FNum":1,"F0md":0,"F0Tg":0]
    var failTarget = false, failRestore = false
    var restores = 0
    let lastFanIssue = "F0Tg 쓰기 실패"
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
let suite = "Mori.Fan.Tests."+UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
var time = 100.0
let hw = FakeFanDevice()
let c = Controller(device: hw, preferences: prefs, time: { time })
let owner = UUID()
var count = 0
func check(_ condition: Bool, _ name: String) {
    if !condition { print("FAIL", name); exit(1) }
    count += 1
}
func apply(_ value: Int = 2317) -> Bool { c.change(value, by:owner).isEmpty }
c.queue.sync {
    prefs.set(true, forKey:"MoriOwnsFan")
    c.start()
    check(hw.restores == 1 && !prefs.bool(forKey:"MoriOwnsFan"), "recover interrupted session")
    hw.model = "unknown"
    check(!apply(), "refuse unsupported hardware")
    hw.model = "Mac17,2"
    hw.thermalState = .serious
    check(!apply(), "respect thermal pressure independent of sensor readings")
    hw.thermalState = .nominal
    hw.readings["FNum"] = 2
    check(!apply(), "refuse a second fan")
    hw.readings["FNum"] = 1
    hw.readings["F0md"] = 3
    check(apply() && hw.readings["F0Tg"] == 2317, "enter minimum")
    check(!c.change(6550, by:UUID()).isEmpty, "reject concurrent client")
    time += 7
    check(c.ping(owner).isEmpty, "renew")
    time += 10
    c.check()
    check(hw.readings["F0md"] == 1, "keep renewed target")
    time += 3
    c.check()
    check(hw.readings["F0md"] == 0, "restore on timeout")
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
    hw.heat = 82
    c.check()
    check(hw.readings["F0Tg"] == 6550, "raise speed")
    hw.heat = 65
    c.check()
    check(hw.readings["F0Tg"] == 2317, "restore selected speed when temperature falls")
    hw.heat = 90
    c.check()
    check(hw.readings["F0md"] == 0, "thermal fallback")
    hw.heat = 60
    hw.failTarget = true
    let failed = c.change(2317, by: owner)
    check(failed.contains("F0Tg") && failed.contains("자동 모드") && hw.readings["F0md"] == 0, "partial write error and rollback")
    hw.failTarget = false
    check(apply(), "re-enter")
    hw.missing = true
    c.check()
    check(hw.readings["F0md"] == 0, "missing sensor fallback")
    hw.missing = false
    check(apply(), "recover sensor")
    hw.failRestore = true
    c.disconnect(owner)
    check(prefs.bool(forKey:"MoriOwnsFan") && hw.readings["F0md"] == 1, "retain recovery marker")
    hw.failRestore = false
    c.check()
    check(!prefs.bool(forKey:"MoriOwnsFan") && hw.readings["F0md"] == 0, "retry on disconnect")
    check(apply() && apply(0) && hw.readings["F0md"] == 0, "manual release")
    check(apply(3200), "start before deadline test")
    time += 11.9
    check(apply(3300), "an in-time adjustment renews the lease")
    time += 12
    check(!apply(3400) && hw.readings["F0md"] == 0 && hw.readings["F0Tg"] == 3300,
          "an expired owner cannot adjust the fan before the next watchdog tick")
    check(apply(3200), "start before delayed request")
    time += 12.1
    hw.failRestore = true
    check(!apply(3400) && prefs.bool(forKey: "MoriOwnsFan") && hw.readings["F0Tg"] == 3200,
          "a late request preserves recovery state on restore failure")
    hw.failRestore = false
    c.check()
    check(hw.readings["F0md"] == 0 && !prefs.bool(forKey: "MoriOwnsFan"), "retry after expiry")
    check(apply(), "start before delayed release")
    time += 12.1
    check(apply(0) && hw.readings["F0md"] == 0, "release is always permitted for the owner")
}
prefs.removePersistentDomain(forName: suite)
print("Passed",count,"simulated fan service checks")
