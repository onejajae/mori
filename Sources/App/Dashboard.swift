import SwiftUI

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
            FanSection(model: model)
            VStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "bolt.fill").foregroundStyle(Palette.amber)
                    Text("전력").fontWeight(.semibold)
                    Spacer()
                    Text(s.battery.state).foregroundStyle(Palette.dim).font(.system(size: 12))
                    Image(nsImage: StatusArt.batteryIcon(s.battery)).renderingMode(.template)
                        .frame(width: StatusArt.batterySize.width, height: StatusArt.batterySize.height).foregroundStyle(Palette.mint).accessibilityHidden(true)
                    Text(s.battery.level.map { "\($0)%" } ?? "–").number(12)
                }
                Divider()
                HStack(spacing: 0) {
                    power("시스템 소비", s.system, Palette.amber)
                    Spacer()
                    power("어댑터 입력", s.battery.input, .primary)
                    Spacer()
                    power((s.battery.watts ?? 0) < -0.05 ? "배터리 방전" : "배터리 충전", s.battery.watts.map(abs), Palette.mint)
                }
            }.surface()
        }
    }
    private func power(_ label: String, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundStyle(Palette.dim)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.show(digits: 1)).number(20).foregroundStyle(color)
                Text(UnitPower.watts.symbol).number(11).foregroundStyle(Palette.dim)
            }
        }
    }
}

struct ScrollToggle: View {
    @Bindable var scroll: ScrollEngine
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
        let tint = scroll.running ? Palette.mint : scroll.enabled ? Palette.amber : Palette.dim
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
