import Foundation

// Display and system sleep may overlap and their wake notifications may be
// delivered in either order. A finished monitor must not restart on wake.
enum SamplingState: Equatable {
    enum Sleep { case system, display }
    case idle, running, paused(Set<Sleep>), finished

    mutating func set(_ reason: Sleep, asleep: Bool) {
        var reasons: Set<Sleep>
        switch self {
        case .idle, .finished: return
        case .running: reasons = []
        case .paused(let current): reasons = current
        }
        if asleep { reasons.insert(reason) } else { reasons.remove(reason) }
        self = reasons.isEmpty ? .running : .paused(reasons)
    }
}

// The reader and its SMC connection never leave this actor. Apply pending
// resets immediately before the read, including after a rapid close/reopen.
actor SensorSampler {
    enum Reset { case none, usage, all }
    private lazy var reader = Reader()

    func read(status: BatteryStatus?, scope: SensorScope, reset: Reset) -> Sample {
        if reset == .all { reader.resetDisplaySensors() }
        if reset != .none { reader.resetCPUUsage() }
        return reader.read(status: status ?? BatteryStatus.current(), scope: scope)
    }
}
