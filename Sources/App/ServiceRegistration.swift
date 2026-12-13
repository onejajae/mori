import ServiceManagement

protocol ServiceRegistration {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

protocol FanRegistration: ServiceRegistration {
    @MainActor func unregisterAndWait() async throws
}

extension SMAppService: FanRegistration {
    @MainActor func unregisterAndWait() async throws {
        try await unregister()
    }
}
