import Foundation

final class Session: NSObject, FanProtocol {
    let id = UUID()
    let controller: Controller

    init(controller: Controller) { self.controller = controller }

    func setTarget(_ request: Int, reply: @escaping FanCallback) {
        DispatchQueue.main.async { [controller, id] in controller.change(request, by: id).send(to: reply) }
    }
    func heartbeat(_ reply: @escaping FanCallback) {
        DispatchQueue.main.async { [controller, id] in controller.ping(id).send(to: reply) }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    let controller: Controller

    init(controller: Controller) { self.controller = controller }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = Session(controller: controller)
        connection.exportedInterface = NSXPCInterface(with: FanProtocol.self)
        connection.exportedObject = session
        let id = session.id
        let release: @Sendable () -> Void = { [controller] in DispatchQueue.main.async { controller.disconnect(id) } }
        connection.invalidationHandler = release
        connection.interruptionHandler = release
        connection.resume()
        return true
    }
}
