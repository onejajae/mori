import Foundation

// Simulations share this interface and never open a writable hardware connection.
protocol FanDevice: AnyObject {
    var model: String { get }
    var thermalState: ProcessInfo.ThermalState { get }
    var lastFanIssue: String { get }
    func getValue(_ key: String) -> Double?
    func setManualTarget(_ rpm: Int) -> Bool
    func useSystemFan() -> Bool
}
