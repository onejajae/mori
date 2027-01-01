#if FAN_SERVICE || SMC_TESTS
import Foundation

// The controller owns the lease, thermal checks and rollback. This adapter
// performs a single transition and only acknowledges confirmed hardware state.
final class SingleFan: FanDevice {
    private let bus: SMCClient
    private(set) var lastFanIssue = ""
    var model: String { Hardware.model }
    var thermalState: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }

    init(bus: SMCClient = SMCClient()) { self.bus = bus }

    func getValue(_ key: String) -> Double? { bus.getValue(key) }

    private func currentMode() throws -> FanMode {
        let reading = try bus.read(Hardware.Key.fanMode, as: .byte)
        guard let mode = FanMode(reading) else { throw SMCFailure.unsupported }
        return mode
    }

    private func ensureMode(_ mode: FanMode) throws -> Bool {
        let current = try currentMode()
        if mode == .automatic && current.isAutomatic { return true }
        if mode == current { return true }
        try bus.apply(.mode(mode))
        return FanReadback.wait(attempts: mode == .forced ? 8 : 11, delay: 0.025) {
            guard let result = try? self.currentMode() else { return false }
            return mode == .automatic ? result.isAutomatic : result == mode
        }
    }

    func setManualTarget(_ rpm: Int) -> Bool {
        lastFanIssue = ""
        guard let policy = FanPolicy(minimum: getValue(Hardware.Key.fanMinimum),
                                     maximum: getValue(Hardware.Key.fanMaximum)),
              policy.limits.contains(rpm) else {
            lastFanIssue = "RPM range"
            return false
        }
        var key = Hardware.Key.fanTarget
        do {
            // Check the target format before switching out of automatic mode.
            _ = try bus.read(key, as: .float)
            key = Hardware.Key.fanMode
            guard try ensureMode(.forced) else {
                lastFanIssue = "confirm " + key
                return false
            }
            key = Hardware.Key.fanTarget
            try bus.apply(.target(rpm, policy))
            let applied = FanReadback.wait(attempts: 31, delay: 0.05) {
                FanReadback.matches(mode: self.getValue(Hardware.Key.fanMode),
                                    target: self.getValue(Hardware.Key.fanTarget), request: rpm)
            }
            if !applied { lastFanIssue = "confirm \(key) \(rpm) RPM" }
            return applied
        } catch {
            lastFanIssue = "\(key) (\(error))"
            return false
        }
    }

    func useSystemFan() -> Bool {
        do {
            if try ensureMode(.automatic) { return true }
            lastFanIssue = "confirm " + Hardware.Key.fanMode
        } catch {
            lastFanIssue = "\(Hardware.Key.fanMode) (\(error))"
        }
        return false
    }
}
#endif
