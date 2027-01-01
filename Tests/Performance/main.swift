// Standalone test process. Never starts the shipping application or fan service.
import AppKit
import SwiftUI
import ServiceManagement
import IOKit
import Darwin

let fanKeys = [Hardware.Key.fanSpeed, Hardware.Key.fanMaximum]

func openSMC() -> io_connect_t {
    let probe = SMCMessage(key: 123, command: 5, size: 4, payload: 27)
    withUnsafeBytes(of: probe.words) { bytes in
        precondition(bytes.count == 80 && bytes[0] == 123 && bytes[28] == 4 &&
                     bytes[40] == 0 && bytes[42] == 5 && bytes[48] == 27)
    }
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    precondition(service != 0)
    defer { IOObjectRelease(service) }
    var conn: io_connect_t = 0
    precondition(IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS)
    return conn
}

private func request(_ message: SMCMessage, on connection: io_connect_t) -> SMCMessage? {
    var output = SMCMessage()
    var size = SMCMessage.byteCount
    let result = withUnsafeBytes(of: message.words) { input in
        withUnsafeMutableBytes(of: &output.words) { reply in
            IOConnectCallStructMethod(connection, 2, input.baseAddress, input.count, reply.baseAddress, &size)
        }
    }
    return result == KERN_SUCCESS && size == SMCMessage.byteCount ? output : nil
}

func probe(_ name: String, conn: io_connect_t, smc: SMCClient) -> BenchKey {
    guard let key = SMCMessage.identifier(name),
          let info = request(SMCMessage(key: key, command: 9), on: conn) else {
        fatalError("Cannot probe \(name)")
    }
    if info.status == 0x84 {
        precondition(!fanKeys.contains(name))
        return BenchKey(key: key, size: 0, replay: 0)
    }
    precondition(info.status == 0 && info.size == 4 && info.format == SMCClient.Format.float.rawValue,
                 "This benchmark only handles 4-byte float sensors")
    guard let value = smc.getValue(name) else { fatalError("No value for \(name)") }
    return BenchKey(key: key, size: 4, replay: Float(value))
}

// Numeric Swift control for separating precomputed keys from a language change.
@inline(never)
func packedSwift(_ conn: io_connect_t, _ keys: UnsafeBufferPointer<BenchKey>) -> BenchResult {
    var result = BenchResult()
    for (i, key) in keys.enumerated() {
        var v = key.replay
        if conn != 0 {
            let packet = SMCMessage(key: key.key, command: key.size > 0 ? 5 : 9, size: key.size)
            guard let output = request(packet, on: conn), output.status == (key.size == 0 ? 0x84 : 0) else {
                result.errors += 1
                continue
            }
            v = Float(bitPattern: output.payload)
        }
        if key.size == 0 { continue }
        if i == keys.count-2 { result.rpm = Double(v) }
        else if i == keys.count-1 { result.maximum = Double(v) }
        else if v > 1 && v < 128 { result.mean += Double(v); result.valid += 1 }
    }
    if result.valid > 0 { result.mean /= Double(result.valid) }
    return result
}

enum Backend: String, CaseIterable {
    case current, swift, c, cpp
    #if HAVE_RUST
    case rust
    #endif
}

struct Variant {
    let backend: Backend
    let skipMissing: Bool
}

func reduceFrame(_ source: Backend, _ keys: [BenchKey], conn: io_connect_t) -> BenchResult {
    keys.withUnsafeBufferPointer { p in
        var r = BenchResult()
        let n = UInt32(p.count)
        switch source {
        case .current:
            // Same compactMap, bounds filter and average as Hardware.temperatures.
            // This replay excludes all SMC reads, key decoding and string conversion.
            let temps = p.dropLast(2).compactMap { $0.size == 0 ? nil : Double($0.replay) }.filter { $0 > 1 && $0 < 128 }
            r.valid = UInt32(temps.count)
            r.mean = temps.isEmpty ? 0 : temps.reduce(0,+) / Double(temps.count)
            r.rpm = Double(p[p.count-2].replay)
            r.maximum = Double(p[p.count-1].replay)
        case .swift: r = packedSwift(conn, p)
        case .c: bench_c(conn, p.baseAddress, n, &r)
        case .cpp: bench_cpp(conn, p.baseAddress, n, &r)
        #if HAVE_RUST
        case .rust: bench_rust(conn, p.baseAddress, n, &r)
        #endif
        }
        return r
    }
}

final class Workload {
    let reader = Reader()
    let conn = openSMC()
    let status = BatteryStatus.current()
    let all: [BenchKey]
    let known: [BenchKey]
    let names: [String]
    let frames: [[BenchKey]]

    init() {
        let connection = conn
        let smc = SMCClient()
        let keys = (Hardware.cpuKeys + fanKeys).map { probe($0, conn: connection, smc: smc) }
        all = keys
        known = keys.filter { $0.size != 0 }
        names = zip(Hardware.cpuKeys,keys).compactMap { $0.1.size != 0 ? $0.0 : nil }
        precondition(!names.isEmpty && status != nil)
        // Different frames prevent invariant hoisting. Include invalid readings,
        // stopped and rotating fans, and a frame with no usable temperature.
        var input: [[BenchKey]] = []
        for i in 0..<128 {
            var frame = keys
            for j in Hardware.cpuKeys.indices {
                if i == 1 { frame[j].replay = 0 }
                else if i > 1 { frame[j].replay += Float((j + i * 3) % 23) / 4 }
            }
            if i == 2 {
                frame[0].replay = .nan; frame[1].replay = .infinity
                frame[3].replay = 1; frame[4].replay = 128
            }
            if i > 0 { frame[keys.count-2].replay = Float((i * 701) % 6400) }
            input.append(frame)
        }
        frames = input
    }
    deinit { IOServiceClose(conn) }

    @inline(never)
    func read(_ mode: Variant) -> Sample {
        if mode.backend == .current {
            // Force a full probe for the uncached control; otherwise exercise the shipping cache.
            if !mode.skipMissing { reader.resetDisplaySensors() }
            return reader.read(status: status, scope: .menuCPU)
        }
        var s = Sample()
        let r = reduceFrame(mode.backend, mode.skipMissing ? known : all, conn: conn)
        precondition(r.errors == 0, "Key availability changed. Repeat the probe.")
        s.cpu = r.valid == 0 ? nil : r.mean
        s.rpm = r.rpm
        s.high = r.maximum
        s.battery = Battery(status: status)
        return s
    }

    func check() {
        for frame in frames {
            let ref = reduceFrame(.current, frame, conn: 0)
            for backend in Backend.allCases {
                for input in [frame,frame.filter({$0.size != 0})] {
                    let r = reduceFrame(backend, input, conn: 0)
                    precondition(r.errors == 0 && r.valid == ref.valid && r.mean == ref.mean &&
                                 r.rpm == ref.rpm && r.maximum == ref.maximum)
                }
            }
        }
        for v in variants {
            let s = read(v)
            precondition(s.cpu != nil && s.rpm != nil && (s.high ?? 0) > 0)
        }
        let missing = zip(Hardware.cpuKeys, all).compactMap { $1.size == 0 ? $0 : nil }
        fputs("Verified \(frames.count) frames. \(all.count) keys, \(known.count) present. Missing: \(missing)\n", stderr)
    }
}

let variants = [false,true].flatMap { skip in Backend.allCases.map { Variant(backend:$0,skipMissing:skip) } }
var scale = mach_timebase_info_data_t()
mach_timebase_info(&scale)
let nsPerTick = Double(scale.numer) / Double(scale.denom)
struct Stamp {
    let time: UInt64
    var info = rusage_info_v6()
    init() {
        time = mach_absolute_time()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        precondition(rc == 0)
    }
    func report(_ start: Stamp, _ name: String, _ round: Int, _ variant: Variant, _ count: Int, _ checksum: Double) {
        let cpu = info.ri_user_time + info.ri_system_time - start.info.ri_user_time - start.info.ri_system_time
        let wall = Double(time-start.time)*nsPerTick
        let divisor = Double(count)
        let us = nsPerTick/1000/divisor
        let numbers = [wall/1000/divisor, Double(cpu)*us, Double(info.ri_instructions-start.info.ri_instructions)/divisor,
                       Double(info.ri_energy_nj-start.info.ri_energy_nj)/1000/divisor, Double(info.ri_phys_footprint)/1048576,
                       checksum]
        print("\(name),\(round),\(variant.backend.rawValue),\(variant.skipMissing ? 1 : 0),\(count)," +
              numbers.map{ String(format:"%.7f",$0) }.joined(separator:","))
        fflush(stdout)
    }
}

// Rotate the starting variant and reverse every complete cycle to balance run order.
func measure(_ name:String, modes:[Variant], repeats:Int, count:Int, pace:useconds_t = 0,
             body: (Variant,Int) -> Double) {
    for block in 0..<repeats {
        for offset in 0..<modes.count {
            let index = block/modes.count % 2 == 0 ? offset : modes.count-1-offset
            let v = modes[(block+index)%modes.count]
            if pace>0 { usleep(pace) }
            autoreleasepool {
                let a=Stamp()
                var checksum=0.0
                for i in 0..<count { checksum += body(v,i) }
                let b=Stamp()
                precondition(checksum.isFinite)
                b.report(a,name,block,v,count,checksum)
            }
        }
    }
}

let header = "test,block,backend,skip_missing,iterations,wall_us,cpu_us,instructions,energy_uj,footprint_mib,checksum"

func run() {
    let w=Workload()
    w.check()
    let all = variants.filter{!$0.skipMissing}
    let rounds = variants.count * 2
    print(header)
    benchmarkTicks(modes:all,rounds:rounds)
    measure("replay",modes:all,repeats:rounds,count:60000) { mode,i in
        let r=reduceFrame(mode.backend,w.frames[i % w.frames.count],conn:0)
        return r.mean+r.maximum+r.rpm+Double(r.valid)
    }
    var baseline = w.read(variants[0])
    baseline.cpu = 43.1
    let pixels = MenuPixels(baseline, configuration: MenuConfiguration())
    measure("poll",modes:variants,repeats:rounds,count:8,pace:30000) { mode,_ in
        let s=w.read(mode)
        guard let t=s.cpu, let fan=s.fanPercent else { fatalError("Incomplete live sample") }
        return t + fan + (MenuPixels(s, configuration: MenuConfiguration()) == pixels ? 1:0)
    }
}

// Optional live trial uses the real SwiftUI menu label. A separate executable
// and inert services leave the installed app, its defaults and the fan untouched.
struct InertService: FanRegistration {
    var status: SMAppService.Status { .notRegistered }
    func register() throws { fatalError() }
    func unregister() throws { fatalError() }
    func unregisterAndWait() async throws { fatalError() }
}

struct Trial {
    let mode: Variant
    let start: Stamp
    var end: Stamp?
    var updated = false
    var temperature = 0.0
}

actor CadenceReader {
    private let workload = Workload()
    func check() { workload.check() }
    func read(_ mode: Variant) -> Sample { workload.read(mode) }
}

@MainActor final class Cadence: NSObject, NSApplicationDelegate {
    let workload = CadenceReader()
    let model = Monitor(fan: FanClient(service: InertService()), loginItem: LoginItem(service: InertService()))
    let modes = variants.filter { !$0.skipMissing || $0.backend == .current }
    var trials: [Trial] = []
    var index = -5
    var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { [self] in
            await workload.check()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 0.15
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func tick() {
        let now = Stamp()
        if index == modes.count * 24 {
            timer?.invalidate()
            print(header)
            for (i,r) in trials.enumerated() {
                let next = i+1 < trials.count ? trials[i+1].start : now
                let scenario = r.updated ? "redraw" : "steady"
                next.report(r.start,scenario,i/modes.count,r.mode,1,r.temperature)
                r.end!.report(r.start,"read",i/modes.count,r.mode,1,r.temperature)
            }
            exit(0)
        }
        let step = index
        index += 1
        let n=modes.count, block=max(step,0)/modes.count
        let offset = max(step,0)%n
        let mode=modes[(block+(block/n%2 == 0 ? offset : n-1-offset))%n]
        if step >= 0 {
            precondition(trials.isEmpty || trials.last!.end != nil)
            trials.append(Trial(mode:mode,start:now))
        }
        Task(priority: .utility) {
            let sample = await workload.read(mode)
            let end = Stamp()
            let updated = model.menu.update(sample, configuration: MenuConfiguration())
            if step >= 0 {
                trials[step].end = end
                trials[step].updated = updated
                trials[step].temperature = sample.cpu!
            }
        }
    }
}

struct TestExtra: App {
    @NSApplicationDelegateAdaptor(Cadence.self) var delegate
    var body: some Scene {
        MenuBarExtra {
            Text("Mori 성능 측정 중").padding()
        } label: {
            MenuBarLabel(model:delegate.model)
        }.menuBarExtraStyle(.window)
    }
}

if CommandLine.arguments.contains("--menu") {
    UserDefaults.standard.register(defaults:["interval":1, "reverseEnabled":false])
    NSApplication.shared.setActivationPolicy(.accessory)
    TestExtra.main()
} else {
    DispatchQueue(label:"Mori.Bench",qos:.utility).async {
        run()
        exit(0)
    }
    dispatchMain()
}
