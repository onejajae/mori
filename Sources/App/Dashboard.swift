import SwiftUI
import ServiceManagement

let mint = Color(nsColor: .systemMint)
let blue = Color(nsColor: .systemBlue)
let amber = Color(nsColor: .systemOrange)
let lilac = Color(nsColor: .systemIndigo)
let dim = Color.primary.opacity(0.76)

extension View {
    func surface(_ inset: CGFloat = 14) -> some View {
        padding(inset).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    func number(_ size: CGFloat = 14) -> some View {
        self.font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
    }
}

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
                    if load != nil { Text("%").number(small ? 8 : 9.5).foregroundStyle(dim) }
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
            case .cpu: return mint
            case .gpu: return blue
            case .memory: return lilac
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
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(dim)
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
                        Text(caption).number(11).foregroundStyle(dim).lineLimit(1).minimumScaleFactor(0.9)
                    }
                } else {
                    VStack(spacing: 4) {
                        coreRow("슈퍼", load: sample.cpuUsage.superCore, color: .cyan)
                        coreRow("효율", load: sample.cpuUsage.efficiency, color: mint)
                    }
                }
            }.frame(maxWidth: .infinity)
        }
        .surface(9)
        .aspectRatio(1, contentMode: .fit)
    }
}

enum Page: String, CaseIterable {
    case home = "현황", settings = "설정"
    var symbol: String {
        switch self {
        case .home: return "waveform.path.ecg"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct Dashboard: View {
    let model: Monitor
    @State var page: Page = .home
    @State var showsCoreGroups = false
    var availableHeight: CGFloat = PopupLayout.size.height
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                NativeSegments(labels: Page.allCases.map(\.rawValue), symbols: Page.allCases.map(\.symbol),
                               selected: Page.allCases.firstIndex(of: page), name: "화면") { index in
                    page = Page.allCases[index]
                }.frame(height: 32)
                ScrollToggle(scroll: model.scroll)
            }
            Group {
                switch page {
                case .home:
                    ScrollView {
                        Overview(model: model, showsCoreGroups: $showsCoreGroups)
                            .padding(1)
                    }.scrollBounceBehavior(.basedOnSize)
                case .settings:
                    SettingsView(model: model)
                        .preference(key: PopupHeight.self, value: PopupLayout.height(page: .settings, manual: false))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }.padding(16).frame(width: PopupLayout.size.width, height: availableHeight)
            .foregroundStyle(.primary).font(.system(size: 13))
            .onChange(of: page, initial: true) { _, next in model.selectPage(next) }
    }
}

struct Overview: View {
    let model: Monitor
    @Binding var showsCoreGroups: Bool
    var s: Sample { model.sample }

    private var cpuTile: some View {
        let hint = showsCoreGroups ? "CPU 전체 사용률과 온도 보기" : "슈퍼·효율 코어 사용률 보기"
        let details = showsCoreGroups
            ? "슈퍼 " + s.cpuUsage.superCore.show("%") + ", 효율 " + s.cpuUsage.efficiency.show("%")
            : "전체 " + s.cpuUsage.total.show("%") + ", " + s.cpu.celsiusText
        return Button { showsCoreGroups.toggle() } label: {
            SensorTile(kind: .cpu, sample: s, showsCoreGroups: showsCoreGroups)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU")
        .accessibilityValue(details)
        .accessibilityHint(hint)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: SensorTile.gap) {
                cpuTile
                SensorTile(kind: .gpu, sample: s)
                SensorTile(kind: .memory, sample: s)
            }
            FanSection(model: model, fan: model.fan)
            VStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "bolt.fill").foregroundStyle(amber)
                    Text("전력").fontWeight(.semibold)
                    Spacer()
                    Text(s.battery.state).foregroundStyle(dim).font(.system(size: 12))
                    Image(nsImage: StatusArt.batteryIcon(s.battery)).renderingMode(.template)
                        .frame(width: StatusArt.batterySize.width, height: StatusArt.batterySize.height).foregroundStyle(mint).accessibilityHidden(true)
                    Text(s.battery.level.map { "\($0)%" } ?? "–").number(12)
                }
                Divider()
                HStack(spacing: 0) {
                    power("시스템 소비", s.system, amber)
                    Spacer()
                    power("어댑터 입력", s.battery.input, .primary)
                    Spacer()
                    power((s.battery.watts ?? 0) < -0.05 ? "배터리 방전" : "배터리 충전", s.battery.watts.map(abs), mint)
                }
            }.surface()
        }
    }
    private func power(_ label: String, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundStyle(dim)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.show(digits: 1)).number(20).foregroundStyle(color)
                Text(UnitPower.watts.symbol).number(11).foregroundStyle(dim)
            }
        }
    }
}

struct ScrollToggle: View {
    @ObservedObject var scroll: ScrollEngine
    @State private var hovering = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var hint: String {
        if !scroll.enabled { return "스크롤 반전 꺼짐 · 클릭하여 켜기" }
        if scroll.running { return "스크롤 반전 켜짐 · 클릭하여 끄기" }
        let reason = scroll.conflict ? "Scroll Reverser 실행 중" :
            scroll.trusted ? "연결 대기 중" : "손쉬운 사용 권한 필요"
        return "스크롤 반전 대기 · " + reason + " · 클릭하여 끄기"
    }

    @ViewBuilder private var icon: some View {
        let tint = scroll.running ? mint : scroll.enabled ? amber : dim
        let waiting = differentiate && scroll.enabled && !scroll.running
        let symbol = Image(systemName: waiting ? "hourglass" : scroll.enabled ? "computermouse.fill" : "computermouse")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
        if #available(macOS 26, *) {
            symbol.glassEffect(.regular.tint(scroll.enabled ? tint.opacity(0.16) : nil).interactive(), in: .circle)
        } else {
            symbol.background(scroll.enabled ? tint.opacity(0.16) : Color.primary.opacity(0.08), in: Circle())
        }
    }

    var body: some View {
        Toggle(isOn: $scroll.enabled) { icon.contentShape(Circle()) }
        .toggleStyle(.button).buttonStyle(.plain)
        // Clear AppKit's help text on exit while the menu bar session is still tracking.
        .onHover { hovering = $0 }
        .help(hovering ? hint : "")
        .accessibilityHint(hint)
        .accessibilityLabel("스크롤 반전")
        .accessibilityValue(scroll.running ? "켜짐" : scroll.enabled ? "대기" : "꺼짐")
    }
}
