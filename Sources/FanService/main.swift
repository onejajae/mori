import Foundation
import Darwin

guard geteuid() == 0, Hardware.supportsFanControl(Hardware.model) else { exit(1) }
let controller = Controller(device: SingleFan())
controller.start()
let delegate = Listener(controller: controller)
let listener = NSXPCListener(machServiceName: FanContract.name)
listener.setConnectionCodeSigningRequirement(FanContract.signature(FanContract.client))
listener.delegate = delegate
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler { exit(controller.restore() ? 0 : 1) }
termination.resume()
listener.resume()
dispatchMain()
