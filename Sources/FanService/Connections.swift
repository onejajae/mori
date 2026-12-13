import Foundation

@MainActor final class Session: NSObject, FanProtocol {
    private let id = UUID()
    private let controller: Controller
    // A user-initiated return to manual control always opens a new connection.
    // A delayed slider event on an old connection must never acquire a new lease.
    private var mayAcquire = true

    nonisolated init(controller: Controller) { self.controller = controller }

    nonisolated func setTarget(_ request: Int, reply: @escaping FanCallback) {
        DispatchQueue.main.async { [self] in
            let response = controller.change(request, by: id, mayAcquire: mayAcquire)
            mayAcquire = false
            response.send(to: reply)
        }
    }

    nonisolated func heartbeat(_ reply: @escaping FanCallback) {
        DispatchQueue.main.async { [self] in controller.ping(id).send(to: reply) }
    }

    func close() {
        mayAcquire = false
        controller.disconnect(id)
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    let controller: Controller

    init(controller: Controller) { self.controller = controller }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = Session(controller: controller)
        connection.exportedInterface = NSXPCInterface(with: FanProtocol.self)
        connection.exportedObject = session
        let release: @Sendable () -> Void = { DispatchQueue.main.async { session.close() } }
        connection.invalidationHandler = release
        connection.interruptionHandler = release
        connection.resume()
        return true
    }
}
