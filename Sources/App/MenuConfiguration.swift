import SwiftUI

enum Metric {
    case cpu, gpu, fan, battery
    var label: String {
        switch self {
        case .cpu: return "CPU 온도"
        case .gpu: return "GPU 온도"
        case .fan: return "팬 속도"
        case .battery: return "배터리 잔량"
        }
    }
    func display(_ s: Sample) -> (String, String) {
        switch self {
        case .cpu: return ("CPU", s.cpu.show("°"))
        case .gpu: return ("GPU", s.gpu.show("°"))
        case .fan: return ("FAN", s.fanPercent.show("%"))
        case .battery: return ("BAT", s.battery.level.map { "\($0)%" } ?? "–")
        }
    }
}

enum MenuTemperature: String, CaseIterable {
    case cpu, gpu

    var label: String { self == .cpu ? "CPU" : "GPU" }
    var title: String { label + " 평균" }
    var menuScope: SensorScope { self == .cpu ? .menuCPU : .menuGPU }
    var metric: Metric { self == .cpu ? .cpu : .gpu }
}

struct MenuConfiguration: Equatable {
    var temperature: MenuTemperature = .cpu
    var battery: BatteryPosition? = .right

    var orderedMetrics: [Metric] {
        let readings = [temperature.metric, .fan]
        switch battery {
        case .left: return [.battery] + readings
        case .right: return readings + [.battery]
        case nil: return readings
        }
    }
}

enum BatteryPosition: String, CaseIterable {
    case left, right

    var label: String { self == .left ? "왼쪽" : "오른쪽" }
}

// Both the menu bar label and settings observe the same defaults directly.
struct MenuBarPreferences: DynamicProperty {
    @AppStorage var menuTemperature: MenuTemperature
    @AppStorage var showBattery: Bool
    @AppStorage var batteryPosition: BatteryPosition

    init(store: UserDefaults = .standard) {
        if store.string(forKey: "menuTemperature") == "higher" {
            store.set(MenuTemperature.cpu.rawValue, forKey: "menuTemperature")
        }
        // Match the original stored strings even if the current labels change.
        switch store.string(forKey: "batteryPosition") {
        case "왼쪽": store.set(BatteryPosition.left.rawValue, forKey: "batteryPosition")
        case "오른쪽": store.set(BatteryPosition.right.rawValue, forKey: "batteryPosition")
        default: break
        }
        // Older versions stored battery visibility in the list of visible metrics.
        let legacyVisibility = store.stringArray(forKey: "metrics")?.contains("battery") ?? true
        _menuTemperature = AppStorage(wrappedValue: .cpu, "menuTemperature", store: store)
        _showBattery = AppStorage(wrappedValue: legacyVisibility, "showBattery", store: store)
        _batteryPosition = AppStorage(wrappedValue: .right, "batteryPosition", store: store)
    }

    var configuration: MenuConfiguration {
        MenuConfiguration(temperature: menuTemperature, battery: batteryPlacement)
    }

    var batteryPlacement: BatteryPosition? {
        get { showBattery ? batteryPosition : nil }
        nonmutating set {
            if let side = newValue, side != batteryPosition { batteryPosition = side }
            if showBattery != (newValue != nil) { showBattery = newValue != nil }
        }
    }
}
