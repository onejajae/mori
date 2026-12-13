import Observation
import ServiceManagement

@MainActor @Observable final class LoginItem {
    private let service: ServiceRegistration
    private let openSettings: () -> Void
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var warning = ""
    var enabled: Bool { status == .enabled || status == .requiresApproval }

    init(service: ServiceRegistration = SMAppService.mainApp,
         openSettings: @escaping () -> Void = { SMAppService.openSystemSettingsLoginItems() }) {
        self.service = service
        self.openSettings = openSettings
    }

    func refresh() { status = service.status }

    func setEnabled(_ newValue: Bool) {
        do {
            refresh()
            if newValue && !enabled { try service.register() }
            if !newValue && enabled { try service.unregister() }
            refresh()
            warning = ""
            if newValue && status == .requiresApproval { openSettings() }
        } catch {
            refresh()
            warning = error.localizedDescription
        }
    }
}
