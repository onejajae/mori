import SwiftUI
import ServiceManagement

// Use AppKit's full-width segmented control for native keyboard and selection behavior.
struct NativeSegments: NSViewRepresentable {
    let labels: [String]
    var symbols: [String] = []
    var tips: [String] = []
    var size: NSControl.ControlSize = .large
    let selected: Int?
    let name: String
    var enabled = true
    let select: (Int) -> Void

    @MainActor final class Target: NSObject {
        var action: (Int) -> Void
        init(_ action: @escaping (Int) -> Void) { self.action = action }
        @objc func change(_ sender: NSSegmentedControl) {
            let i = sender.selectedSegment
            if i >= 0 && i < sender.segmentCount { action(i) }
        }
    }
    func makeCoordinator() -> Target { Target(select) }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Target.change(_:)))
        control.segmentDistribution = .fillEqually
        control.controlSize = size
        if size == .small { control.font = .systemFont(ofSize: 12) }
        // The macOS 27 tabs role adds a second glass rim inside the panel.
        if #available(macOS 27, *) { control.role = .valueSelection }
        if !symbols.isEmpty { control.selectedSegmentBezelColor = .systemGray }
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(name)
        for (i, symbol) in symbols.enumerated() {
            control.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: i)
        }
        return control
    }
    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.action = select
        control.isEnabled = enabled
        if control.selectedSegment != (selected ?? -1) { control.selectedSegment = selected ?? -1 }
        for (i, tip) in tips.enumerated() { control.setToolTip(tip, forSegment: i) }
    }
}

enum FanControlMode: String, CaseIterable {
    case manual = "수동", automatic = "자동"

    static func limits(_ sample: Sample) -> ClosedRange<Int>? {
        FanPolicy(minimum: sample.low, maximum: sample.high)?.limits
    }

    func request(for sample: Sample) -> Int? {
        if self == .automatic { return 0 }
        guard let limits = Self.limits(sample), let rpm = sample.rpm, rpm.isFinite, rpm >= 0 else { return nil }
        return Int(min(Double(limits.upperBound), max(Double(limits.lowerBound), rpm.rounded())))
    }

    static func selected(for sample: Sample, active: Int) -> FanControlMode? {
        if active > 0 { return .manual }
        return FanMode(sample.mode)?.isAutomatic == true ? .automatic : nil
    }
}

// Scale the measured RPM into a readable rotation rate without aliasing the blades.
// Carry the current angle across sensor updates to avoid jumps when RPM changes.
struct RotorMotion {
    private(set) var rate: Double = 0
    private var origin = 0.0
    private var phase = 0.0

    static func rate(rpm: Double?, limit: Double?, visible: Bool, reduced: Bool) -> Double {
        guard visible, !reduced, let rpm, rpm.isFinite, rpm > 0,
              let limit, limit.isFinite, limit > 0 else { return 0 }
        return 2 * min(rpm / limit, 1)
    }

    func turns(at time: Double) -> Double {
        (phase + max(0, time - origin) * rate).truncatingRemainder(dividingBy: 1)
    }

    mutating func change(to next: Double, at time: Double) {
        phase = turns(at: time)
        origin = time
        rate = next
    }
}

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
                .foregroundStyle(blue)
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
            Text("목표 \(value) RPM").monospacedDigit().font(.caption).foregroundStyle(dim)
        }
    }
}

struct FanSection: View {
    let model: Monitor
    @ObservedObject var fan: FanClient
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
                    Text("고온 보호 작동 중").font(.caption).foregroundStyle(amber)
                }
                Spacer()
                Text(s.rpm.show(" RPM")).number()
                Text(s.fanPercent.show("%")).number(12).foregroundStyle(dim)
            }
            if selection != .manual {
                Gauge(value: s.fanPercent ?? 0, in: 0...100) { EmptyView() }
                    .gaugeStyle(.linearCapacity).tint(blue)
                    .frame(height: 5).clipShape(Capsule()).overlay(.quaternary, in: Capsule())
                    .accessibilityHidden(true) // The header already announces RPM and percentage.
            }
            NativeSegments(labels: FanControlMode.allCases.map(\.rawValue),
                           tips: ["현재 회전수에서 수동 조절을 시작합니다", "macOS가 팬 속도를 조절합니다"],
                           selected: selection.flatMap { FanControlMode.allCases.firstIndex(of: $0) },
                           name: "팬 제어", enabled: canSelect) { index in
                let mode = FanControlMode.allCases[index]
                guard mode != selection, let rpm = mode.request(for: s) else { return }
                fan.apply(rpm)
            }.frame(height: 30)
            if selection == .manual, let limits {
                ManualFanSlider(limits: limits, target: fan.active, apply: fan.apply)
                    .disabled(fan.busy || fan.status != .enabled)
            }
            if limits == nil {
                Text("팬 속도 범위를 확인할 수 없습니다.").font(.caption).foregroundStyle(dim)
            } else if fan.active == 0 && FanMode(s.mode) == .forced && !fan.busy {
                Text("다른 앱의 팬 제어를 자동으로 전환하세요.").font(.caption).foregroundStyle(dim)
            }
            if !fan.message.isEmpty {
                Text(fan.message).font(.caption).foregroundStyle(amber).fixedSize(horizontal: false, vertical: true)
            }
        }.surface(12)
            .preference(key: PopupHeight.self, value: PopupLayout.height(page: .home, manual: selection == .manual))
            .onChange(of: fan.active) { _, _ in if model.popupVisible { model.tick() } }
    }
}

private struct SettingsGroup<Rows: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 15)
                Text(title).fontWeight(.semibold)
            }
            .font(.system(size: 12))
            .accessibilityAddTraits(.isHeader)
            .frame(height: 18)
            rows()
        }
        .padding(.horizontal, 12).padding(.top, 7).padding(.bottom, 4)
        .surface(0)
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var control: () -> Control

    var body: some View {
        LabeledContent {
            HStack(spacing: 6, content: control).fixedSize()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(dim) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minHeight: 28)
    }
}

private struct MenuBarSettings: View {
    @Bindable var model: Monitor
    private var preferences: MenuBarPreferences

    init(model: Monitor) {
        self.model = model
        preferences = MenuBarPreferences(store: model.store)
    }
    private let placements: [BatteryPosition?] = [nil, .left, .right]

    var body: some View {
        SettingsGroup(title: "메뉴바", symbol: "menubar.rectangle", tint: mint) {
            SettingsRow(title: "온도 표시 기준") {
                let sources = MenuTemperature.allCases
                NativeSegments(labels: sources.map(\.label), tips: sources.map(\.title), size: .small,
                               selected: sources.firstIndex(of: preferences.menuTemperature), name: "온도 표시 기준") {
                    preferences.menuTemperature = sources[$0]
                }.frame(width: 180, height: 20)
            }
            Divider()
            SettingsRow(title: "배터리 표시") {
                NativeSegments(labels: placements.map { $0?.label ?? "끔" }, size: .small,
                               selected: placements.firstIndex(of: preferences.batteryPlacement), name: "배터리 표시") {
                    preferences.batteryPlacement = placements[$0]
                }.frame(width: 180, height: 20)
            }
            Divider()
            SettingsRow(title: "갱신 주기") {
                Picker("갱신 주기", selection: $model.interval) {
                    ForEach(Monitor.intervals, id: \.self) { Text("\($0)초").tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
    }
}

private struct ScrollSettings: View {
    @ObservedObject var scroll: ScrollEngine
    var body: some View {
        SettingsGroup(title: "마우스", symbol: "computermouse", tint: blue) {
            SettingsRow(title: "스크롤 반전", detail: "트랙패드 제외") {
                if scroll.enabled && !scroll.trusted {
                    Button("손쉬운 사용 허용") { scroll.requestAccess() }
                }
                Toggle("스크롤 반전", isOn: $scroll.enabled).labelsHidden()
            }
            Divider()
            SettingsRow(title: "휠 한 칸 이동량") {
                if scroll.enabled && scroll.conflict {
                    Text("Scroll Reverser 종료 필요").font(.caption).foregroundStyle(amber)
                } else if scroll.enabled && scroll.trusted && !scroll.running {
                    Text("연결 대기 중").font(.caption).foregroundStyle(amber)
                }
                Picker("휠 한 칸 이동량", selection: $scroll.wheelStep) {
                    Text("시스템 기본").tag(0)
                    ForEach(1...30, id: \.self) { Text("\($0)줄").tag($0) }
                }.labelsHidden().fixedSize().disabled(!scroll.enabled)
            }
        }
    }
}

private struct FanAccessSettings: View {
    @ObservedObject var fan: FanClient
    var body: some View {
        SettingsRow(title: "팬 제어 권한") {
            if fan.status == .enabled || fan.status == .requiresApproval {
                if fan.status == .requiresApproval {
                    Text("승인 대기").font(.caption).foregroundStyle(amber)
                }
                Menu("관리") {
                    Button("시스템 설정 열기") { SMAppService.openSystemSettingsLoginItems() }
                    Divider()
                    Button(fan.active == 0 ? "권한 해제" : "자동 모드에서 해제 가능") { fan.remove() }
                        .disabled(fan.active != 0 || fan.busy)
                }.fixedSize().accessibilityLabel("팬 제어 권한 관리")
            } else {
                Text("수동 모드 선택 시 요청").font(.caption).foregroundStyle(dim)
            }
        }
    }
}

enum AboutPanel {
    static func credits(for license: URL) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return NSAttributedString(string: "오픈소스 라이선스", attributes: [
            .link: license, .font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style
        ])
    }

    @MainActor static func show() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let license = Bundle.main.url(forResource: "Licenses", withExtension: "txt") {
            options[.credits] = credits(for: license)
        }
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
}

private struct SettingsFooter: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack {
            Button {
                dismiss()
                // Let MenuBarExtra finish closing before activating the independent panel.
                DispatchQueue.main.async { AboutPanel.show() }
            } label: {
                Label("앱 정보", systemImage: "info.circle")
            }.fixedSize()
            Spacer()
            Button { NSApp.terminate(nil) } label: {
                Label("종료", systemImage: "power")
            }.help("Mori 종료")
        }.padding(.horizontal, 13).frame(height: 24)
    }
}

struct SettingsView: View {
    let model: Monitor
    var body: some View {
        VStack(spacing: 8) {
            ScrollView {
                VStack(spacing: 8) {
                    MenuBarSettings(model: model)
                    ScrollSettings(scroll: model.scroll)
                    SettingsGroup(title: "일반", symbol: "gearshape", tint: lilac) {
                        SettingsRow(title: "로그인 시 시작") {
                            if model.loginStatus == .requiresApproval {
                                Button("승인 대기 · 설정 열기") { model.setLogin(true) }
                                    .help("시스템 설정에서 Mori의 로그인 항목을 허용하세요")
                            }
                            Toggle("로그인 시 시작", isOn: Binding(get: { model.login }, set: { model.setLogin($0) }))
                                .labelsHidden()
                        }
                        if !model.warning.isEmpty {
                            Text(model.warning).font(.caption).foregroundStyle(amber)
                                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
                        }
                        Divider()
                        FanAccessSettings(fan: model.fan)
                    }
                }.padding(1)
            }.scrollBounceBehavior(.basedOnSize)
            SettingsFooter()
        }
        .controlSize(.small).toggleStyle(.switch)
        .onAppear { model.refreshLogin() }
    }
}
