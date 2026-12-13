import Foundation
import Darwin

// All hardware access is serialized. The UI never writes an SMC key.
final class Controller: @unchecked Sendable {
    #if FAN_SERVICE
    static let shared = Controller(device: SMC.shared)
    #endif
    let queue = DispatchQueue(label: "Mori.Fan.Controller")
    private let timer: DispatchSourceTimer
    private let smc: FanDevice
    private var lease = Lease()
    private var request = 0
    private var lastTarget = 0
    private var recovering = false
    private let marker = "MoriOwnsFan"
    private let time: () -> TimeInterval
    private let preferences: UserDefaults
    private var now: TimeInterval { time() }
    init(device: FanDevice, preferences: UserDefaults = .standard, time: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.smc = device
        self.preferences = preferences
        self.time = time
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.schedule(deadline: .distantFuture)
    }
    func start() {
        if preferences.bool(forKey: marker) { recovering = true; restore() }
        if recovering { watch() }
        timer.resume()
    }
    private func watch() {
        timer.schedule(deadline: .now() + FanContract.watchdogInterval,
                       repeating: FanContract.watchdogInterval, leeway: .milliseconds(100))
    }
    private func mark(_ active: Bool) -> Bool {
        preferences.set(active, forKey: marker)
        return preferences.synchronize()
    }
    @discardableResult func restore() -> Bool {
        guard lease.owner != nil || recovering else { return true }
        lease = Lease()
        lastTarget = 0
        request = 0
        recovering = !smc.useSystemFan()
        if !recovering {
            timer.schedule(deadline: .distantFuture)
            _ = mark(false)
        }
        return !recovering
    }
    func disconnect(_ id: UUID) {
        if lease.owner == id { restore() }
    }
    private func desired(_ value: Int) -> Int? {
        guard Hardware.supportsFanControl(smc.model), smc.getValue(Hardware.Key.fanCount) == 1,
              let policy = FanPolicy(minimum: smc.getValue(Hardware.Key.fanMinimum), maximum: smc.getValue(Hardware.Key.fanMaximum)),
              let cpu = Hardware.temperatures(Hardware.cpuKeys, read: smc.getValue).max(),
              let gpu = Hardware.temperatures(Hardware.gpuKeys, read: smc.getValue).max(),
              smc.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        else { return nil }
        return policy.target(value, hottest: max(cpu,gpu))
    }
    func change(_ value: Int, by id: UUID) -> String {
        if let other = lease.owner, other != id { return "다른 Mori 세션에서 제어 중입니다." }
        if value == 0 { return restore() ? "" : "자동 복귀를 재시도하고 있습니다." }
        guard !recovering, let target = desired(value) else {
            restore()
            return "센서, 온도 또는 회전 범위를 확인하세요. 수동 제어를 중단했습니다."
        }
        if lease.owner == nil {
            guard FanMode(smc.getValue(Hardware.Key.fanMode))?.isAutomatic == true else {
                return "기존 팬 제어 앱을 자동 모드로 바꾼 뒤 다시 시도하세요."
            }
            guard mark(true) else { return "복구 상태를 저장하지 못했습니다." }
        }
        // An adjustment may arrive after expiry, before the next watchdog tick.
        // Check after the sensor reads and use the same instant for renewal.
        let instant = now
        if lease.owner == nil {
            watch()
        } else if !lease.valid(id, instant) {
            return restore() ? "팬 제어 시간이 만료되어 자동 모드로 복귀했습니다." : "자동 복귀를 재시도하고 있습니다."
        }
        lease.renew(id, instant)
        request = value
        guard smc.setManualTarget(target) else {
            let reason = smc.lastFanIssue
            return reason + (restore() ? " · 자동 모드로 복귀했습니다." : " · 자동 복귀 재시도 중입니다.")
        }
        lastTarget = target
        return ""
    }
    func ping(_ id: UUID) -> String {
        let instant = now
        guard lease.valid(id, instant) else {
            disconnect(id)
            return "안전을 위해 제어가 중단되었습니다. 팬 모드를 확인하세요."
        }
        lease.renew(id, instant)
        return ""
    }
    func check() {
        if recovering { restore(); return }
        guard let id = lease.owner else { return }
        guard lease.valid(id, now), let target = desired(request),
              FanReadback.matches(mode: smc.getValue(Hardware.Key.fanMode), target: smc.getValue(Hardware.Key.fanTarget), request: lastTarget)
        else { restore(); return }
        if target != lastTarget {
            guard smc.setManualTarget(target) else { restore(); return }
            lastTarget = target
        }
    }
}

