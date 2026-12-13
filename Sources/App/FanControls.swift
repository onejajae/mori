import Foundation

enum FanControlMode: String, CaseIterable {
    case manual = "수동", automatic = "자동"

    static func limits(_ sample: Sample) -> ClosedRange<Int>? {
        FanPolicy(minimum: sample.low, maximum: sample.high)?.limits
    }

    func request(for sample: Sample) -> Int? {
        if self == .automatic { return 0 }
        guard let limits = Self.limits(sample), let rpm = sample.rpm, rpm.isFinite, rpm >= 0 else { return nil }
        return Int(min(Double(limits.upperBound), max(Double(limits.lowerBound), rpm.rounded())))
    }

    static func selected(for sample: Sample, active: Int) -> FanControlMode? {
        if active > 0 { return .manual }
        return FanMode(sample.mode)?.isAutomatic == true ? .automatic : nil
    }
}

// Scale the measured RPM into a readable rotation rate without aliasing the blades.
// Carry the current angle across sensor updates to avoid jumps when RPM changes.
struct RotorMotion {
    private(set) var rate: Double = 0
    private var origin = 0.0
    private var phase = 0.0

    static func rate(rpm: Double?, limit: Double?, visible: Bool, reduced: Bool) -> Double {
        guard visible, !reduced, let rpm, rpm.isFinite, rpm > 0,
              let limit, limit.isFinite, limit > 0 else { return 0 }
        return 2 * min(rpm / limit, 1)
    }

    func turns(at time: Double) -> Double {
        (phase + max(0, time - origin) * rate).truncatingRemainder(dividingBy: 1)
    }

    mutating func change(to next: Double, at time: Double) {
        phase = turns(at: time)
        origin = time
        rate = next
    }
}
