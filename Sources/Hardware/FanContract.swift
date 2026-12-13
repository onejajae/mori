import Foundation

enum FanContract {
    static let name = "local.onejajae.Mori.Fan"
    static let client = "local.onejajae.Mori"

    // One missed heartbeat should time out at the client before the service lease expires.
    static let watchdogInterval: TimeInterval = 2
    static let heartbeatInterval: TimeInterval = 3
    static let replyTimeout: TimeInterval = 7
    static let leaseDuration: TimeInterval = 12

    static func signature(_ identifier: String) -> String {
        "identifier \"\(identifier)\" and anchor apple generic and certificate leaf = H\"\(signerHash)\""
    }
}

@objc(MoriFanProtocol) protocol FanProtocol {
    // 0 returns control to macOS. Manual requests are bounded by the hardware RPM range.
    func setTarget(_ request: Int, reply: @escaping (String) -> Void)
    func heartbeat(_ reply: @escaping (String) -> Void)
}

enum FanReadback {
    static func matches(mode: Double?, target: Double?, request: Int) -> Bool {
        guard FanMode(mode) == .forced, let target, target.isFinite else { return false }
        return abs(target - Double(request)) <= 2
    }

    // Called on the serial service queue only. Never reissue a hardware write while waiting.
    static func wait(attempts: Int, delay: TimeInterval, until condition: () -> Bool) -> Bool {
        for index in 0..<attempts {
            if index > 0 { Thread.sleep(forTimeInterval: delay) }
            if condition() { return true }
        }
        return false
    }
}

struct Lease {
    var owner: UUID?
    var deadline: TimeInterval = 0
    mutating func renew(_ id: UUID, _ now: TimeInterval) {
        owner = id
        deadline = now + FanContract.leaseDuration
    }
    func valid(_ id: UUID, _ now: TimeInterval) -> Bool { owner == id && now < deadline }
}
