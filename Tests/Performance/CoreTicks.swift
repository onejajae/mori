// Compare the production CPU reducer with one pass over the same prepacked ticks.
// Preparing rows is intentionally outside the timing for every backend.
import Foundation

private struct TickFrame {
    let old: [CPUTicks]
    let new: [CPUTicks]
    let rows: [BenchTicks]
}

@inline(never)
private func nativeTicks(_ rows: [BenchTicks]) -> BenchUsage {
    var busy0: UInt64 = 0, busy1: UInt64 = 0, total0: UInt64 = 0, total1: UInt64 = 0
    for r in rows {
        let active = UInt64(r.busy &- r.oldBusy)
        let ticks = active &+ UInt64(r.idle &- r.oldIdle)
        if r.group == 0 { busy0 &+= active; total0 &+= ticks }
        else { busy1 &+= active; total1 &+= ticks }
    }
    func percent(_ busy: UInt64, _ ticks: UInt64) -> Double {
        ticks == 0 ? -1 : 100 * Double(busy) / Double(ticks)
    }
    return BenchUsage(total: percent(busy0 &+ busy1, total0 &+ total1),
                      efficiency: percent(busy0, total0), superCore: percent(busy1, total1))
}

func benchmarkTicks(modes: [Variant], rounds: Int) {
    let groups = CPUUsage.groups()
    precondition(!groups.isEmpty && (0..<groups.count).allSatisfy { groups[$0] != nil })
    let frames = (0..<128).map { seed -> TickFrame in
        let rows = (0..<groups.count).map { i -> BenchTicks in
            let before = UInt32.max - UInt32(seed)
            let busy = UInt32((seed * 19 + i * 7) % 101)
            let idle = UInt32(101 + (i % 7)) - busy
            return BenchTicks(group: groups[i] == .efficiency ? 0 : 1, oldBusy: before, oldIdle: 80,
                              busy: before &+ busy, idle: 80 + idle)
        }
        return TickFrame(old: rows.map { CPUTicks(busy: $0.oldBusy, idle: $0.oldIdle) },
                         new: rows.map { CPUTicks(busy: $0.busy, idle: $0.idle) }, rows: rows)
    }
    func usage(_ mode: Backend, _ frame: TickFrame) -> BenchUsage {
        let n = UInt32(frame.rows.count)
        switch mode {
        case .current:
            let u = CPUUsage.delta(frame.old,frame.new,groups:groups)
            return BenchUsage(total: u.total ?? -1, efficiency: u.efficiency ?? -1, superCore: u.superCore ?? -1)
        case .swift: return nativeTicks(frame.rows)
        case .c: return usage_c(frame.rows,n)
        case .cpp: return usage_cpp(frame.rows,n)
        #if HAVE_RUST
        case .rust: return usage_rust(frame.rows,n)
        #endif
        }
    }
    for f in frames {
        let ref = usage(.current,f)
        for mode in modes {
            let v = usage(mode.backend,f)
            precondition(v.total == ref.total && v.efficiency == ref.efficiency && v.superCore == ref.superCore)
        }
    }
    measure("cores",modes:modes,repeats:rounds,count:40000) { mode,i in
        let v=usage(mode.backend,frames[i % frames.count])
        return v.total + v.efficiency + v.superCore
    }
}
