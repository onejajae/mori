// Opt-in diagnostic build only. Uses the normal signed client and its registered service.
// Refuse to take control of a running fan or start without a cool, healthy sample.
import Foundation
import ServiceManagement

@MainActor enum LiveFanCheck {
    static func run(checkMotion: Bool = false) -> Int32 {
        let client = FanClient()
        let smc = SMCClient()
        let s = Reader().read()
        let temps = Hardware.temperatures(Hardware.cpuKeys + Hardware.gpuKeys, read: smc.getValue)
        print("daemon status", client.status.rawValue, "peak", temps.max() ?? -1, "rpm", s.rpm ?? -1)
        guard client.status == .enabled, Hardware.supportsFanControl(Hardware.model), FanMode(s.mode) == .automatic,
              s.rpm == 0, let peak = temps.max(), peak < 75, let low = s.low, let high = s.high,
              low >= 1500, low < 3200, high > 3200 else { return 2 }
        let request = checkMotion ? 3200 : Int(low)
        let start = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - start }
        var last = "", seen = false, spinning = false
        func observe() {
            let mode = smc.getValue(Hardware.Key.fanMode) ?? -1
            let target = smc.getValue(Hardware.Key.fanTarget) ?? -1
            let rpm = smc.getValue(Hardware.Key.fanSpeed) ?? -1
            if FanReadback.matches(mode: mode, target: target, request: request) { seen = true }
            if FanMode(mode) == .forced && abs(rpm - Double(request)) < 160 { spinning = true }
            let detail = "mode=\(mode) target=\(target) rpm=\(Int(rpm)) active=\(client.active) busy=\(client.busy) \(client.message)"
            if detail != last {
                print(String(format:"%7.3f",elapsed()),detail)
                last = detail
            }
        }
        func step() {
            observe()
            RunLoop.main.run(until:Date(timeIntervalSinceNow:elapsed() < 0.25 ? 0.002 : 0.03))
        }
        observe()
        client.apply(request)
        repeat { step() } while elapsed() < (checkMotion ? 4.5 : 2.8) && (client.busy || client.active > 0)
        let success = seen && !client.busy && client.active > 0 && client.message.isEmpty
        if client.active > 0 && !client.busy {
            client.apply(0)
            while client.busy && elapsed() < 6 { step() }
        }
        client.stop()
        let end = elapsed() + 1.5
        while elapsed() < end { step() }
        observe()
        let automatic = FanMode(smc.getValue(Hardware.Key.fanMode))?.isAutomatic == true
        print("accepted",success,"spinning",spinning,"auto restored",automatic)
        return success && automatic && (!checkMotion || spinning) ? 0 : 1
    }
}
