import SwiftUI
import ServiceManagement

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
                if let detail { Text(detail).font(.caption).foregroundStyle(Palette.dim) }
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
        SettingsGroup(title: "메뉴바", symbol: "menubar.rectangle", tint: Palette.mint) {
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
    @Bindable var scroll: ScrollEngine
    var body: some View {
        SettingsGroup(title: "마우스", symbol: "computermouse", tint: Palette.blue) {
            SettingsRow(title: "스크롤 반전", detail: "트랙패드 제외") {
                if scroll.enabled && !scroll.trusted {
                    Button("손쉬운 사용 허용") { scroll.requestAccess() }
                }
                Toggle("스크롤 반전", isOn: $scroll.enabled).labelsHidden()
            }
            Divider()
            SettingsRow(title: "휠 한 칸 이동량") {
                if scroll.enabled && scroll.conflict {
                    Text("Scroll Reverser 종료 필요").font(.caption).foregroundStyle(Palette.amber)
                } else if scroll.enabled && scroll.trusted && !scroll.running {
                    Text("연결 대기 중").font(.caption).foregroundStyle(Palette.amber)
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
    let fan: FanClient
    var body: some View {
        SettingsRow(title: "팬 제어 권한") {
            if fan.status == .enabled || fan.status == .requiresApproval {
                if fan.status == .requiresApproval {
                    Text("승인 대기").font(.caption).foregroundStyle(Palette.amber)
                }
                Menu("관리") {
                    Button("시스템 설정 열기") { SMAppService.openSystemSettingsLoginItems() }
                    Divider()
                    Button(fan.active == 0 ? "권한 해제" : "자동 모드에서 해제 가능") { fan.remove() }
                        .disabled(fan.active != 0 || fan.busy)
                }.fixedSize().accessibilityLabel("팬 제어 권한 관리")
            } else {
                Text("수동 모드 선택 시 요청").font(.caption).foregroundStyle(Palette.dim)
            }
        }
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
                    SettingsGroup(title: "일반", symbol: "gearshape", tint: Palette.lilac) {
                        SettingsRow(title: "로그인 시 시작") {
                            if model.loginItem.status == .requiresApproval {
                                Button("승인 대기 · 설정 열기") { model.loginItem.setEnabled(true) }
                                    .help("시스템 설정에서 Mori의 로그인 항목을 허용하세요")
                            }
                            Toggle("로그인 시 시작", isOn: Binding(get: { model.loginItem.enabled }, set: { model.loginItem.setEnabled($0) }))
                                .labelsHidden()
                        }
                        if !model.loginItem.warning.isEmpty {
                            Text(model.loginItem.warning).font(.caption).foregroundStyle(Palette.amber)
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
        .onAppear { model.loginItem.refresh() }
    }
}
