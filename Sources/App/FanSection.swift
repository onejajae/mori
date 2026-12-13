import SwiftUI

struct FanRotor: View {
    let sample: Sample
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var motion = RotorMotion()
    private var rate: Double {
        RotorMotion.rate(rpm: sample.rpm, limit: sample.high, visible: visible, reduced: reduced)
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: rate == 0)) { _ in
            Image(systemName: "fanblades.fill").font(.system(size: 18))
                .frame(width: 21, height: 21)
                .rotationEffect(.degrees(360 * motion.turns(at: ProcessInfo.processInfo.systemUptime)))
                .foregroundStyle(Palette.blue)
        }
        .onChange(of: rate, initial: true) { _, newRate in
            motion.change(to: newRate, at: ProcessInfo.processInfo.systemUptime)
        }
        .accessibilityHidden(true)
    }
}

struct ManualFanSlider: View {
    let limits: ClosedRange<Int>
    let target: Int
    let apply: (Int) -> Void
    @State private var draft: Int?
    @State private var editing = false
    private var value: Int { min(limits.upperBound, max(limits.lowerBound, draft ?? target)) }

    private func commit(_ rpm: Int) {
        draft = nil
        if target != rpm { apply(rpm) }
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 9) {
                Button("최소") { commit(limits.lowerBound) }
                    .help("최저 회전 속도 \(limits.lowerBound) RPM · 완전 정지는 자동 모드에서만 가능합니다")
                Slider(value: Binding(get: { Double(value) }, set: { newValue in
                    let next = Int(newValue.rounded())
                    draft = next
                    // Keyboard and accessibility changes can arrive without a drag.
                    if !editing {
                        DispatchQueue.main.async {
                            if !editing, draft == next { commit(next) }
                        }
                    }
                }), in: Double(limits.lowerBound)...Double(limits.upperBound), onEditingChanged: { dragging in
                    editing = dragging
                    if !dragging, let draft { commit(draft) }
                })
                .accessibilityLabel("수동 팬 속도")
                .accessibilityValue("\(value) RPM")
                Button("최대") { commit(limits.upperBound) }
                    .help("최고 회전 속도 \(limits.upperBound) RPM")
            }.controlSize(.small)
            Text("목표 \(value) RPM").monospacedDigit().font(.caption).foregroundStyle(Palette.dim)
        }
    }
}

struct FanModePicker: View {
    @Binding var selection: FanControlMode?

    var body: some View {
        let picker = Picker("팬 제어", selection: $selection) {
            ForEach(FanControlMode.allCases, id: \.self) { mode in
                Text(mode.rawValue)
                    .frame(maxWidth: .infinity)
                    .tag(Optional(mode))
                    .help(mode == .manual ? "현재 회전수에서 수동 조절을 시작합니다" : "macOS가 팬 속도를 조절합니다")
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.large)

        if #available(macOS 26, *) {
            picker.buttonSizing(.flexible)
        } else {
            picker
        }
    }
}

struct FanSection: View {
    let model: Monitor
    private var fan: FanClient { model.fan }
    private var s: Sample { model.sample }
    private var limits: ClosedRange<Int>? {
        Hardware.supportsFanControl(Hardware.model) ? FanControlMode.limits(s) : nil
    }
    private var selection: FanControlMode? { FanControlMode.selected(for: s, active: fan.active) }
    private var canSelect: Bool {
        if fan.busy { return false }
        if fan.active > 0 { return true }
        return limits != nil && selection != nil &&
            FanControlMode.manual.request(for: s) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                FanRotor(sample: s, visible: model.popupVisible)
                Text("팬").fontWeight(.semibold)
                if fan.busy { ProgressView().controlSize(.small) }
                if fan.active > 0, let target = s.target, let high = s.high,
                   Double(fan.active) < high - 2, target >= high - 2 {
                    Text("고온 보호 작동 중").font(.caption).foregroundStyle(Palette.amber)
                }
                Spacer()
                Text(s.rpm.show(" RPM")).number()
                Text(s.fanPercent.show("%")).number(12).foregroundStyle(Palette.dim)
            }
            if selection != .manual {
                Gauge(value: s.fanPercent ?? 0, in: 0...100) { EmptyView() }
                    .gaugeStyle(.linearCapacity).tint(Palette.blue)
                    .frame(height: 5).clipShape(Capsule()).overlay(.quaternary, in: Capsule())
                    .accessibilityHidden(true) // The header already announces RPM and percentage.
            }
            FanModePicker(selection: Binding(
                get: { selection },
                set: { mode in
                    guard canSelect, let mode, mode != selection, let rpm = mode.request(for: s) else { return }
                    fan.apply(rpm)
                }
            ))
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
            .disabled(!canSelect)
            if selection == .manual, let limits {
                ManualFanSlider(limits: limits, target: fan.active, apply: fan.apply)
                    .disabled(fan.busy || fan.status != .enabled)
            }
            if limits == nil {
                Text("팬 속도 범위를 확인할 수 없습니다.").font(.caption).foregroundStyle(Palette.dim)
            } else if fan.active == 0 && FanMode(s.mode) == .forced && !fan.busy {
                Text("다른 앱의 팬 제어를 자동으로 전환하세요.").font(.caption).foregroundStyle(Palette.dim)
            }
            if !fan.message.isEmpty {
                Text(fan.message).font(.caption).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
            }
        }.surface(12)
            .onChange(of: fan.active) { _, _ in if model.popupVisible { model.tick() } }
    }
}
