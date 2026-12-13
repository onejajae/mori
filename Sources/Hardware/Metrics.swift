import Foundation
import IOKit
import IOKit.ps

enum Hardware {
    static let model: String = {
        var buf = [CChar](repeating: 0, count: 128), size = buf.count
        return sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 ? String(cString: buf) : ""
    }()
    // Stats v3.1.3 Modules/Sensors/values.swift, M5 thermal zones.
    static let cpuKeys = ["Tp00","Tp04","Tp08","Tp0C","Tp0G","Tp0K","Tp0O","Tp0R","Tp0U",
                          "Tp0X","Tp0a","Tp0d","Tp0g","Tp0j","Tp0m","Tp0p","Tp0u","Tp0y"]
    static let gpuKeys = ["Tg0U","Tg0X","Tg0d","Tg0g","Tg0j","Tg1Y","Tg1c","Tg1g"]
    static func temperatures(_ keys: [String]) -> [Double] {
        keys.compactMap { SMC.shared.getValue($0) }.filter { (1...128).contains($0) }
    }
}

struct BatteryStatus: Equatable {
    let level: Int
    let plugged: Bool
    let charging: Bool

    init?(_ description: [String: Any]) {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              description[kIOPSIsPresentKey] as? Bool != false,
              let capacity = (description[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
              let maximum = (description[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue,
              maximum.isFinite, maximum > 0, capacity.isFinite, capacity >= 0,
              let state = description[kIOPSPowerSourceStateKey] as? String,
              state == kIOPSACPowerValue || state == kIOPSBatteryPowerValue,
              let isCharging = description[kIOPSIsChargingKey] as? Bool else { return nil }
        level = Int((min(capacity, maximum) / maximum * 100).rounded())
        plugged = state == kIOPSACPowerValue
        charging = plugged && isCharging
    }

    static func current() -> BatteryStatus? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            if let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
               let status = BatteryStatus(info) { return status }
        }
        return nil
    }
}

struct Battery {
    var level: Int?
    var plugged = false
    var charging = false
    var watts: Double?
    var load: Double?
    var input: Double?

    init(_ properties: [String: Any] = [:], status: BatteryStatus? = nil) {
        level = status?.level ?? (properties["CurrentCapacity"] as? NSNumber)?.intValue
        plugged = status?.plugged ?? properties["ExternalConnected"] as? Bool ?? false
        charging = status?.charging ?? properties["IsCharging"] as? Bool ?? false
        let telemetry = properties["PowerTelemetryData"] as? [String: Any]
        func power(_ name: String) -> Double? {
            guard let number = telemetry?[name] as? NSNumber else { return nil }
            let w = number.doubleValue / 1000
            return (0...300).contains(w) ? w : nil
        }
        load = power("SystemLoad")
        input = plugged ? power("SystemPowerIn") : (level == nil ? nil : 0)
        if let current = (properties["InstantAmperage"] ?? properties["Amperage"]) as? NSNumber,
           let mv = properties["Voltage"] as? NSNumber {
            // IORegistry sometimes encodes negative mA as an unsigned integer.
            let signed = Double(current.int32Value) * mv.doubleValue / 1_000_000
            if abs(signed) < 300 && mv.doubleValue > 0 { watts = signed }
        }
    }
    enum Bolt { case none, outline, filled }
    var bolt: Bolt {
        guard plugged else { return .none }
        return charging ? .filled : .outline
    }
    var chargeWatts: Double? { watts.map { max(0, $0) } }
    var state: String {
        if level == nil { return "확인 중" }
        if (watts ?? 0) < -0.05 { return "방전 중" }
        if charging { return "충전 중" }
        if plugged { return level == 100 ? "충전 완료" : "충전 대기" }
        return "배터리 사용 중"
    }
}

struct Sample {
    var cpu: Double?, gpu: Double?, gpuLoad: Double?
    var cpuUsage = CPUUsage()
    var rpm: Double?, low: Double?, high: Double?, mode: Double?, target: Double?
    var system: Double?, used: Double?
    var battery = Battery()
    var total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    var fanPercent: Double? {
        guard let rpm, let high, high > 0 else { return nil }
        return min(100, max(0, rpm * 100 / high))
    }
    var memoryPercent: Double? { used.map { min(100, max(0, $0 * 100 / total)) } }
    var modeText: String {
        switch mode {
        case 0, 3: return "자동"
        case 1: return "수동"
        default: return "확인 중"
        }
    }
}

enum SensorFormat {
    // Keep fractional precision fixed, without adding separators to RPM or menu bar digits.
    static func number(_ digits: Int) -> FloatingPointFormatStyle<Double> {
        .number.grouping(.never).precision(.fractionLength(digits))
    }
}

extension Optional where Wrapped == Double {
    func show(_ unit: String = "", digits: Int = 0) -> String {
        guard let value = self, value.isFinite else { return "–" }
        return value.formatted(SensorFormat.number(digits)) + unit
    }

    var celsiusText: String {
        guard let value = self, value.isFinite else { return "–" }
        return Measurement(value: value, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .asProvided, numberFormatStyle: SensorFormat.number(1)))
    }
}

enum CoreGroup { case efficiency, superCore }

struct CPUTicks {
    let busy: UInt32
    let idle: UInt32
}

struct CPUUsage {
    var total: Double?
    var efficiency: Double?
    var superCore: Double?

    // The registry identifies the M5 Super cluster as P. Do not infer the
    // cluster from sensor names or from discovery order.
    static func groups() -> [Int: CoreGroup] {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return [:] }
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var map: [Int: CoreGroup] = [:]
        while true {
            let core = IOIteratorNext(iterator)
            guard core != 0 else { break }
            defer { IOObjectRelease(core) }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(core, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let id = property("logical-cpu-id") as? NSNumber,
                  let type = property("cluster-type") as? Data else { continue }
            switch type.first {
            case UInt8(ascii: "E"): map[id.intValue] = .efficiency
            case UInt8(ascii: "P"): map[id.intValue] = .superCore
            default: continue
            }
        }
        return map
    }

    static func delta(_ old: [CPUTicks], _ new: [CPUTicks], groups: [Int: CoreGroup]) -> CPUUsage {
        guard old.count == new.count else { return CPUUsage() }
        func percentage(_ group: CoreGroup?) -> Double? {
            var busy = 0.0, idle = 0.0
            for i in new.indices where group == nil || groups[i] == group {
                busy += Double(new[i].busy &- old[i].busy)
                idle += Double(new[i].idle &- old[i].idle)
            }
            return busy + idle > 0 ? 100 * busy / (busy + idle) : nil
        }
        // Include every core's ticks in the total, even if the topology is unavailable.
        return CPUUsage(total: percentage(nil), efficiency: percentage(.efficiency), superCore: percentage(.superCore))
    }
}

enum SensorScope: Equatable {
    case menuCPU, menuGPU, overview

    var cpu: Bool { self != .menuGPU }
    var gpu: Bool { self != .menuCPU }
}

// Used only on the app's serial measurement queue. The fan service always
// reads the full thermal groups and its own current control limits.
struct DisplaySensors {
    typealias Read = (String) -> (value: Double?, missing: Bool)
    private var cpuKeys = Hardware.cpuKeys
    private var gpuKeys = Hardware.gpuKeys
    private var maximum: Double?
    private var refreshAt: TimeInterval = 0

    private static func mean(_ keys: inout [String], read: Read) -> Double? {
        var sum = 0.0
        var count = 0
        for key in keys {
            let reading = read(key)
            if reading.missing {
                keys.removeAll { $0 == key }
            } else if let value = reading.value, (1...128).contains(value) {
                sum += value
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }

    mutating func sample(scope: SensorScope, now: TimeInterval, read: Read) -> Sample {
        if now >= refreshAt {
            cpuKeys = Hardware.cpuKeys
            gpuKeys = Hardware.gpuKeys
            maximum = nil
            refreshAt = now + 60
        }
        var s = Sample()
        if scope.cpu { s.cpu = Self.mean(&cpuKeys, read: read) }
        if scope.gpu { s.gpu = Self.mean(&gpuKeys, read: read) }
        s.rpm = read("F0Ac").value
        // Only a confirmed stop makes the percentage independent of the
        // exact maximum. Never reuse this value for the manual slider.
        if scope == .overview || s.rpm != 0 || maximum == nil {
            maximum = read("F0Mx").value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        s.high = maximum
        return s
    }
}

final class Reader {
    private var display = DisplaySensors()
    private var previous: [CPUTicks] = []
    private let groups = CPUUsage.groups()
    private var lastUsage = CPUUsage()
    private var lastTime: TimeInterval = 0
    private let host = mach_host_self()
    deinit { mach_port_deallocate(mach_task_self_, host) }

    func resetCPUUsage() {
        previous = []
        lastTime = 0
        lastUsage = CPUUsage()
    }

    func resetDisplaySensors() {
        display = DisplaySensors()
    }

    private func cpuUsage() -> CPUUsage {
        let now = ProcessInfo.processInfo.systemUptime
        // Reopening the popup can trigger a second read within one scheduler tick.
        if !previous.isEmpty && now - lastTime < 0.25 { return lastUsage }
        var cores: natural_t = 0, count: mach_msg_type_number_t = 0
        var memory: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &memory, &count) == KERN_SUCCESS,
              let memory else { return CPUUsage() }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: memory),
                          vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        guard Int(count) == Int(cores) * stride else { return CPUUsage() }
        let current = (0..<Int(cores)).map { i in
            func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: memory[i * stride + Int(state)]) }
            return CPUTicks(busy: ticks(CPU_STATE_USER) &+ ticks(CPU_STATE_SYSTEM) &+ ticks(CPU_STATE_NICE),
                            idle: ticks(CPU_STATE_IDLE))
        }
        let usage = CPUUsage.delta(previous, current, groups: groups)
        if usage.total == nil && now - lastTime < 1 { return lastUsage }
        previous = current
        lastTime = now
        lastUsage = usage
        return usage
    }

    private func ram() -> Double? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm)/4)
        let rc = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard rc == KERN_SUCCESS else { return nil }
        let pages = Double(vm.internal_page_count) + Double(vm.wire_count)
                  + Double(vm.compressor_page_count) - Double(vm.purgeable_count)
        return max(0, pages) * Double(vm_kernel_page_size) / 1_073_741_824
    }

    private func properties(_ name: String, _ keys: [String]) -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var result = [String: Any]()
        for key in keys {
            result[key] = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        return result
    }

    func read(status: BatteryStatus? = BatteryStatus.current(), scope: SensorScope = .overview) -> Sample {
        let smc = SMC.shared
        var s = display.sample(scope: scope, now: ProcessInfo.processInfo.systemUptime, read: smc.sensorReading)
        let fallbackKeys = ["CurrentCapacity", "ExternalConnected", "IsCharging"]
        guard scope == .overview else {
            let fallback = status == nil ? properties("AppleSmartBattery", fallbackKeys) : [:]
            s.battery = Battery(fallback, status: status)
            return s
        }
        s.cpuUsage = cpuUsage()
        let gpu = properties("IOAccelerator", ["PerformanceStatistics"])["PerformanceStatistics"] as? [String: Any]
        s.gpuLoad = (gpu?["Device Utilization %"] as? NSNumber)?.doubleValue
        s.low = smc.getValue("F0Mn")
        s.mode = smc.getValue("F0md")
        s.target = smc.getValue("F0Tg")
        s.used = ram()
        // IOPowerSources supplies the user-visible state. The registry still supplies watts.
        var keys = ["Voltage", "InstantAmperage", "Amperage", "PowerTelemetryData"]
        if status == nil { keys += fallbackKeys }
        s.battery = Battery(properties("AppleSmartBattery", keys), status: status)
        s.system = smc.getValue("PSTR").flatMap { (0.01...300).contains($0) ? $0 : nil } ?? s.battery.load
        if s.battery.plugged, let dc = smc.getValue("PDTR"), (0...300).contains(dc) {
            s.battery.input = dc
        }
        return s
    }
}
