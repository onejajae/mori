import SwiftUI

enum MenuTemperature: String, CaseIterable {
    case cpu, gpu

    var label: String { self == .cpu ? "CPU" : "GPU" }
    var title: String { label + " 평균" }
    var menuScope: SensorScope { self == .cpu ? .menuCPU : .menuGPU }
    func value(in sample: Sample) -> Double? { self == .cpu ? sample.cpu : sample.gpu }
}

struct MenuConfiguration: Equatable {
    var temperature: MenuTemperature = .cpu

    func readings(_ sample: Sample) -> (temperature: String, fan: String) {
        (temperature.value(in: sample).show("°"), sample.fanPercent.show("%"))
    }

    func description(_ sample: Sample) -> String {
        let rows = readings(sample)
        let level = sample.battery.level.map { "\($0)%" } ?? "–"
        return "\(temperature.label) 온도 \(rows.temperature)  ·  팬 속도 \(rows.fan)  ·  배터리 잔량 \(level) (\(sample.battery.state))"
    }
}

// The menu bar label and settings observe the same temperature preference.
struct MenuBarPreferences: DynamicProperty {
    @AppStorage var menuTemperature: MenuTemperature

    init(store: UserDefaults = .standard) {
        if store.string(forKey: "menuTemperature") == "higher" {
            store.set(MenuTemperature.cpu.rawValue, forKey: "menuTemperature")
        }
        _menuTemperature = AppStorage(wrappedValue: .cpu, "menuTemperature", store: store)
    }

    var configuration: MenuConfiguration {
        MenuConfiguration(temperature: menuTemperature)
    }
}
