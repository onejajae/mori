import Foundation
import Darwin

// The daemon has its own main queue. Serialize sensor access, XPC requests,
// disconnects, the watchdog and SIGTERM there, independently of the UI process.
@MainActor final class Controller {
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
        timer = DispatchSource.makeTimerSource(queue: .main)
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
    func change(_ value: Int, by id: UUID, mayAcquire: Bool) -> FanReply {
        if let other = lease.owner, other != id { return FanReply(.otherSession) }
        if value == 0 { return restore() ? .success : FanReply(.recoveryPending) }
        guard mayAcquire || lease.owner == id else {
            return FanReply(recovering ? .recoveryPending : .controlStopped)
        }
        guard !recovering, let target = desired(value) else {
            return FanReply(restore() ? .policyDenied : .recoveryPending)
        }
        if lease.owner == nil {
            guard FanMode(smc.getValue(Hardware.Key.fanMode))?.isAutomatic == true else {
                return FanReply(.externalControl)
            }
            guard mark(true) else { return FanReply(.persistenceFailed) }
        }
        // An adjustment may arrive after expiry, before the next watchdog tick.
        // Check after the sensor reads and use the same instant for renewal.
        let instant = now
        if lease.owner == nil {
            watch()
        } else if !lease.valid(id, instant) {
            return FanReply(restore() ? .expired : .recoveryPending)
        }
        lease.renew(id, instant)
        request = value
        guard smc.setManualTarget(target) else {
            let reason = smc.lastFanIssue
            return FanReply(restore() ? .targetFailed : .recoveryPending, detail: reason)
        }
        lastTarget = target
        return .success
    }
    func ping(_ id: UUID) -> FanReply {
        let instant = now
        guard lease.valid(id, instant) else {
            disconnect(id)
            return FanReply(recovering ? .recoveryPending : .controlStopped)
        }
        lease.renew(id, instant)
        return .success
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
