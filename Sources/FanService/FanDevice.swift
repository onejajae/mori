import Foundation

// Simulations supply the same interface without compiling any SMC writes.
protocol FanDevice: AnyObject {
    var model: String { get }
    var thermalState: ProcessInfo.ThermalState { get }
    var lastFanIssue: String { get }
    func getValue(_ key: String) -> Double?
    func setManualTarget(_ rpm: Int) -> Bool
    func useSystemFan() -> Bool
}

#if FAN_SERVICE
extension SMC: FanDevice {
    var model: String { Hardware.model }
    var thermalState: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }
}
#endif
