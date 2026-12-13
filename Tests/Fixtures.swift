import Foundation
import ServiceManagement
import IOKit.ps

final class FakeRegistration: FanRegistration {
    var status = SMAppService.Status.notRegistered
    var registrations = 0
    func register() { registrations += 1; status = .requiresApproval }
    func unregister() { status = .notRegistered }
    var unregisterHook: (@MainActor () async throws -> Void)?
    private(set) var removalAttempts = 0
    @MainActor func unregisterAndWait() async throws {
        removalAttempts += 1
        try await unregisterHook?()
        unregister()
    }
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
    func withMonitor(manual: Bool = false, _ body: (Monitor) throws -> Void) throws {
        try withStore { store in
            let service = FakeRegistration()
            if manual { service.status = .enabled }
            let fan = FanClient(service: service, makeConnection: {
                preconditionFailure("A preview must never connect to the installed fan service")
            })
            let model = Monitor(store: store, tap: FakeTap(), fan: fan,
                                loginItem: LoginItem(service: FakeRegistration()))
            defer { model.finish() }
            try body(model)
        }
    }

    func waitUntil(_ condition: () -> Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }
}
