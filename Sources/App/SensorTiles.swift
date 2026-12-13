import SwiftUI

struct UsageGauge: View {
    let label: String
    let load: Double?
    let tint: Color
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let small = diameter < 40
        let percent = min(100, max(0, load ?? 0))
        Gauge(value: percent, in: 0...100) { EmptyView() }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tint)
            .fixedSize()
            // The system ring has an intrinsic diameter independent of controlSize.
            .visualEffect { view, geometry in
                view.scaleEffect(diameter / max(1, geometry.size.width))
            }
            .frame(width: diameter, height: diameter)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: percent)
            .overlay {
                HStack(alignment: .firstTextBaseline, spacing: small ? 0 : 1) {
                    Text(load.show()).number(small ? 11 : 15.5)
                    if load != nil { Text("%").number(small ? 8 : 9.5).foregroundStyle(Palette.dim) }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: diameter * 0.77)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label + " 사용률")
            .accessibilityValue(load.show("%"))
    }
}

struct SensorTile: View {
    enum Kind: String, CaseIterable {
        case cpu = "CPU", gpu = "GPU", memory = "RAM"
        var symbol: String {
            switch self {
            case .cpu: return "cpu"
            case .gpu: return "display"
            case .memory: return "memorychip"
            }
        }
        var color: Color {
            switch self {
            case .cpu: return Palette.mint
            case .gpu: return Palette.blue
            case .memory: return Palette.lilac
            }
        }
    }
    let kind: Kind
    let sample: Sample
    var showsCoreGroups = false
    static let gap: CGFloat = 9
    var memoryText: String {
        let total = sample.total.formatted(SensorFormat.number(1))
        return "\(sample.used.show(digits: 1))/\(total) \(UnitInformationStorage.gigabytes.symbol)"
    }

    private func coreRow(_ label: String, load: Double?, color: Color) -> some View {
        HStack(spacing: 14) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.dim)
                .accessibilityHidden(true)
            UsageGauge(label: label, load: load, tint: color, diameter: 35)
        }
    }

    var usage: Double? {
        switch kind {
        case .cpu: return sample.cpuUsage.total
        case .gpu: return sample.gpuLoad
        case .memory: return sample.memoryPercent
        }
    }

    var caption: String? {
        switch kind {
        case .cpu: return showsCoreGroups ? nil : sample.cpu.celsiusText
        case .gpu: return sample.gpu.celsiusText
        case .memory: return memoryText
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: kind.symbol).foregroundStyle(kind.color)
                    .font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
                Text(kind.rawValue).font(.system(size: 11, weight: .semibold)).fixedSize()
                Spacer(minLength: 0)
            }.frame(height: 15)
            Spacer(minLength: 3)
            Group {
                if let caption {
                    VStack(spacing: 6) {
                        UsageGauge(label: kind == .memory ? "메모리" : kind.rawValue,
                                   load: usage, tint: kind.color, diameter: 52)
                        Text(caption).number(11).foregroundStyle(Palette.dim).lineLimit(1).minimumScaleFactor(0.9)
                    }
                } else {
                    VStack(spacing: 4) {
                        coreRow("슈퍼", load: sample.cpuUsage.superCore, color: .cyan)
                        coreRow("효율", load: sample.cpuUsage.efficiency, color: Palette.mint)
                    }
                }
            }.frame(maxWidth: .infinity)
        }
        .surface(9)
        .aspectRatio(1, contentMode: .fit)
    }
}
