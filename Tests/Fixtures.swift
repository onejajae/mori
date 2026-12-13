import Foundation
import ServiceManagement
import IOKit.ps

final class FakeRegistration: ServiceRegistration {
    var status = SMAppService.Status.notRegistered
    var registrations = 0
    func register() { registrations += 1; status = .requiresApproval }
    func unregister() { status = .notRegistered }
}

final class FakeTap: ScrollTap {
    var isActive = false
    var wheelStep = 0
}

func source(_ changes: [String: Any] = [:]) -> BatteryStatus? {
    let paused: [String: Any] = [
        kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 40,
        kIOPSMaxCapacityKey: 50, kIOPSPowerSourceStateKey: kIOPSACPowerValue,
        kIOPSIsChargingKey: false, kIOPSIsPresentKey: true
    ]
    return BatteryStatus(paused.merging(changes) { _, value in value })
}

@MainActor extension Checks {
    func withMonitor(_ body: (Monitor) throws -> Void) throws {
        try withStore { store in
            let model = Monitor(store: store, tap: FakeTap(), fan: FanClient(service: FakeRegistration()),
                                loginService: FakeRegistration())
            defer { model.finish() }
            try body(model)
        }
    }
}
