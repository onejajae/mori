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

// Keep the selectors distinct from the original single-string replies. An
// unupdated helper cannot accidentally acknowledge a request as successful.
typealias FanCallback = @Sendable (Int, String?) -> Void

@objc(MoriFanProtocol) protocol FanProtocol {
    @objc(setFanTarget:reply:) func setTarget(_ request: Int, reply: @escaping FanCallback)
    @objc(renewFanLease:) func heartbeat(_ reply: @escaping FanCallback)
}

struct FanReply: Equatable, Sendable {
    // Explicit wire values. The optional detail contains only a device diagnostic.
    enum Code: Int, Sendable {
        case success = 0
        case otherSession = 1
        case policyDenied = 2
        case externalControl = 3
        case persistenceFailed = 4
        case expired = 5
        case controlStopped = 6
        case targetFailed = 7
        case recoveryPending = 8
        case unknown = -1
    }

    let code: Code
    let detail: String?

    init(_ code: Code, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }

    init(rawCode: Int, detail: String?) {
        self.init(Code(rawValue: rawCode) ?? .unknown, detail: detail)
    }

    func send(to callback: FanCallback) { callback(code.rawValue, detail) }
    static let success = FanReply(.success)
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
