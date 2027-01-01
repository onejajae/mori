import Foundation

@MainActor extension Checks {
    func fanConnection() {
        run("XPC round trip") {
            try withStore { store in
                let device = FakeFanDevice()
                let controller = Controller(device: device, preferences: store, time: { device.time })
                controller.start()
                let listener = NSXPCListener.anonymous()
                let delegate = Listener(controller: controller)
                listener.delegate = delegate
                listener.resume()
                let registration = FakeRegistration()
                registration.status = .enabled
                let client = FanClient(service: registration, makeConnection: {
                    NSXPCConnection(listenerEndpoint: listener.endpoint)
                })
                // No sampling timer: exercise the UI state before the next sensor read.
                let model = Monitor(store: store, tap: FakeTap(), fan: client,
                                    loginItem: LoginItem(service: FakeRegistration()))
                defer {
                    model.finish()
                    listener.invalidate()
                    controller.restore()
                    withExtendedLifetime(delegate) {}
                }

                @MainActor func apply(_ target: Int) {
                    client.apply(target)
                    let end = ProcessInfo.processInfo.systemUptime + 2
                    while client.busy && ProcessInfo.processInfo.systemUptime < end {
                        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                    }
                    check(!client.busy, "receive reply for \(target)")
                }

                client.apply(3200)
                check(client.busy, "manual request is pending")
                client.remove()
                check(registration.removalAttempts == 0 && !client.removing, "no removal during XPC request")
                waitUntil { !client.busy }
                check(!client.busy, "receive initial manual reply")
                check(client.active == 3200 && client.message.isEmpty, "enter manual mode through XPC")
                client.apply(3600)
                check(client.busy && client.active == 3200 && client.sliderTarget == 3600,
                      "display the requested RPM while keeping the confirmed speed")
                client.apply(3800)
                check(client.sliderTarget == 3600, "ignore overlapping adjustments")
                waitUntil { !client.busy }
                check(client.active == 3600 && client.sliderTarget == 3600 && device.readings["F0Tg"] == 3600,
                      "adjust on the current lease")
                model.sample.mode = device.readings["F0md"]
                model.sample.target = device.readings["F0Tg"]
                client.apply(0)
                check(client.busy && client.sliderTarget == 3600, "keep the slider steady until automatic mode is confirmed")
                check(FanMode(model.sample.mode) == .forced, "pending release keeps the manual reading")
                waitUntil { !client.busy }
                check(client.active == 0 && client.sliderTarget == 0 && device.readings["F0md"] == 0, "release through XPC")
                check(FanControlMode.selected(for: model.sample, active: client.active) == .automatic &&
                      model.sample.target == nil, "no transient external-control warning while the popup shrinks")
                apply(3100)
                model.sample.mode = device.readings["F0md"]
                device.time += FanContract.leaseDuration
                client.renewLease()
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                while client.active != 0 && ProcessInfo.processInfo.systemUptime < deadline {
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                }
                check(client.active == 0 && !client.message.isEmpty && device.readings["F0md"] == 0,
                      "reject an expired heartbeat through XPC")
                check(FanMode(model.sample.mode) == .forced, "an error must not fabricate an automatic confirmation")

                apply(3200)
                device.time += FanContract.leaseDuration
                controller.check()
                check(device.readings["F0md"] == 0, "watchdog released before a delayed XPC request")
                apply(3350)
                check(client.active == 0 && !client.message.isEmpty && device.readings["F0md"] == 0 &&
                      device.readings["F0Tg"] == 3200, "a stale session cannot reacquire after watchdog release")

                apply(3150)
                check(client.active == 3150, "a fresh connection can acquire after expiry")
                client.stop()
                let disconnectDeadline = ProcessInfo.processInfo.systemUptime + 2
                while device.readings["F0md"] != 0 && ProcessInfo.processInfo.systemUptime < disconnectDeadline {
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                }
                check(device.readings["F0md"] == 0, "disconnect releases the device")

                device.failTarget = true
                apply(3400)
                check(client.active == 0 && client.message.contains("F0Tg") && client.message.contains("자동 모드"),
                      "typed failure and underlying diagnostic reach the client")
                check(registration.registrations == 0, "connection test never registers a service")
            }
        }
    }
}
