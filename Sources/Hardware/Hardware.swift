import Foundation

enum Hardware {
    static let model: String = {
        var buf = [UInt8](repeating: 0, count: 128), size = buf.count
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buf.prefix { $0 != 0 }, as: UTF8.self)
    }()

    // Fan writes have only been verified on the single-fan 14-inch M5.
    static func supportsFanControl(_ model: String) -> Bool { model == "Mac17,2" }

    enum Key {
        static let fanCount = "FNum"
        static let fanSpeed = "F0Ac"
        static let fanMinimum = "F0Mn"
        static let fanMaximum = "F0Mx"
        static let fanMode = "F0md"
        static let fanTarget = "F0Tg"
        static let systemPower = "PSTR"
        static let adapterPower = "PDTR"
    }

    // Stats v3.1.3 Modules/Sensors/values.swift, M5 thermal zones.
    static let cpuKeys = ["Tp00","Tp04","Tp08","Tp0C","Tp0G","Tp0K","Tp0O","Tp0R","Tp0U",
                          "Tp0X","Tp0a","Tp0d","Tp0g","Tp0j","Tp0m","Tp0p","Tp0u","Tp0y"]
    static let gpuKeys = ["Tg0U","Tg0X","Tg0d","Tg0g","Tg0j","Tg1Y","Tg1c","Tg1g"]
    static let temperatureRange = 1.0...128.0

    static func temperatures(_ keys: [String], read: (String) -> Double?) -> [Double] {
        keys.compactMap(read).filter(temperatureRange.contains)
    }
}

enum FanMode: UInt8 {
    case automatic = 0
    case forced = 1
    case auto3 = 3

    init?(_ reading: Double?) {
        guard let reading, let raw = UInt8(exactly: reading) else { return nil }
        self.init(rawValue: raw)
    }

    var isAutomatic: Bool { self == .automatic || self == .auto3 }
}

struct FanPolicy {
    let limits: ClosedRange<Int>

    init?(minimum: Double?, maximum: Double?) {
        guard let minimum, let maximum, (500...11000).contains(minimum),
              (501...12000).contains(maximum) else { return nil }
        // Keep even fractional sensor limits inside the hardware's range.
        let low = Int(minimum.rounded(.up)), high = Int(maximum.rounded(.down))
        guard high > low else { return nil }
        limits = low...high
    }

    func target(_ request: Int, hottest: Double) -> Int? {
        guard limits.contains(request), (1..<90).contains(hottest) else { return nil }
        return hottest >= 80 ? limits.upperBound : request
    }
}
