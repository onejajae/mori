import ServiceManagement

protocol ServiceRegistration {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: ServiceRegistration {}
