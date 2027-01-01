import SwiftUI
import ServiceManagement

struct SettingsMenu: View {
    let model: Monitor
    private var preferences: MenuBarPreferences

    private init(model: Monitor) {
        self.model = model
        preferences = MenuBarPreferences(store: model.store)
    }

    static func make(for model: Monitor) -> NSHostingMenu<Self> {
        model.scroll.reconcile()
        model.loginItem.refresh()
        model.fan.refresh()
        return NSHostingMenu(rootView: Self(model: model))
    }

    var body: some View {
        scrolling
        Divider()
        display
        Divider()
        login
        fanAccess
        Divider()
        Button("Mori 정보") { AboutPanel.show() }
        Button("Mori 종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder private var scrolling: some View {
        @Bindable var scroll = model.scroll
        Toggle("스크롤 반전", isOn: $scroll.enabled)
            .help("트랙패드 제외")
        if scroll.enabled {
            if !scroll.mouseConnected {
                Text("마우스 연결 대기 중")
            } else if !scroll.trusted {
                Button("손쉬운 사용 허용…") { scroll.requestAccess() }
            }
            if scroll.conflict {
                Text("Scroll Reverser 종료 필요")
            } else if scroll.trusted && !scroll.running {
                Text("스크롤 반전 시작 대기 중")
            }
            Picker("휠 한 칸 이동량", selection: $scroll.wheelStep) {
                Text("시스템 기본").tag(0)
                ForEach(1...30, id: \.self) { Text("\($0)줄") }
            }.pickerStyle(.menu)
        } else {
            // Disabling the picker alone still leaves its parent menu openable.
            Text("휠 한 칸 이동량")
        }
    }

    private func preference<Value>(_ key: ReferenceWritableKeyPath<MenuBarPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: key] }, set: { value in
            preferences[keyPath: key] = value
            model.configureMenu(preferences.configuration)
        })
    }

    @ViewBuilder private var display: some View {
        @Bindable var model = model
        Picker("온도 표시 기준", selection: preference(\.menuTemperature)) {
            ForEach(MenuTemperature.allCases, id: \.self) { source in
                Text(source.label).help(source.title)
            }
        }.pickerStyle(.menu)
        Picker("배터리 표시", selection: preference(\.batteryPlacement)) {
            Text("끔").tag(nil as BatteryPosition?)
            ForEach(BatteryPosition.allCases, id: \.self) { side in
                Text(side.label).tag(side)
            }
        }.pickerStyle(.menu)
        Picker("갱신 주기", selection: $model.interval) {
            ForEach(Monitor.intervals, id: \.self) { Text("\($0)초") }
        }.pickerStyle(.menu)
    }

    @ViewBuilder private var login: some View {
        let item = model.loginItem
        Toggle("로그인 시 시작", isOn: Binding(get: { item.enabled }, set: { item.setEnabled($0) }))
        if item.status == .requiresApproval {
            Button("로그인 승인 대기 · 설정 열기…") { item.setEnabled(true) }
        }
        if !item.warning.isEmpty { Text(item.warning) }
    }

    private var fanAccess: some View {
        let fan = model.fan
        return Menu("팬 제어 권한") {
            if fan.removing { Text("권한 해제 중…") }
            else if fan.status == .requiresApproval { Text("승인 대기") }
            if fan.status == .enabled || fan.status == .requiresApproval {
                Button("시스템 설정 열기…") { SMAppService.openSystemSettingsLoginItems() }
                Divider()
                Button(fan.active == 0 ? "권한 해제" : "자동 모드에서 해제 가능") { fan.remove() }
                    .disabled(fan.active != 0 || fan.busy)
            } else {
                Text("수동 모드 선택 시 요청")
            }
        }
    }
}
