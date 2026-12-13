import Foundation
import Darwin

final class Session: NSObject, FanProtocol {
    let id = UUID()
    func setTarget(_ request: Int, reply: @escaping (String) -> Void) {
        let c = Controller.shared
        c.queue.async { reply(c.change(request, by: self.id)) }
    }
    func heartbeat(_ reply: @escaping (String) -> Void) {
        let c = Controller.shared
        c.queue.async { reply(c.ping(self.id)) }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = Session()
        connection.exportedInterface = NSXPCInterface(with: FanProtocol.self)
        connection.exportedObject = session
        let c = Controller.shared
        let id = session.id
        let release: @Sendable () -> Void = { c.queue.async { c.disconnect(id) } }
        connection.invalidationHandler = release
        connection.interruptionHandler = release
        connection.resume()
        return true
    }
}

guard geteuid() == 0, Hardware.supportsFanControl(Hardware.model) else { exit(1) }
let controller = Controller.shared
controller.start()
let delegate = Listener()
let listener = NSXPCListener(machServiceName: FanContract.name)
listener.setConnectionCodeSigningRequirement(FanContract.signature(FanContract.client))
listener.delegate = delegate
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: controller.queue)
termination.setEventHandler { exit(controller.restore() ? 0 : 1) }
termination.resume()
listener.resume()
dispatchMain()
