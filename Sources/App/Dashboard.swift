import SwiftUI

struct Dashboard: View {
    let model: Monitor
    @State var showsCoreGroups = false
    var availableHeight: CGFloat = .infinity

    var body: some View {
        let minimum = PopupLayout.minimumHeight(manual: model.fan.active > 0)
        let content = Overview(model: model, showsCoreGroups: $showsCoreGroups).padding(1)
        // Measure the wrapped content at the full popup width. A scroller should
        // only take space when the entire dashboard cannot fit on this screen.
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
                .padding(16)
            ScrollView { content }
                .scrollBounceBehavior(.basedOnSize)
                .padding(16)
                .frame(height: availableHeight.isFinite ? availableHeight : nil)
        }
        .frame(minHeight: min(minimum, availableHeight), maxHeight: availableHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: PopupLayout.size.width)
        .foregroundStyle(.primary)
        .font(.system(size: 13))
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
