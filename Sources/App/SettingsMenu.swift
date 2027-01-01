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
            .help("일반 마우스 휠은 한 칸에 3줄씩 이동합니다. 트랙패드는 그대로 사용합니다.")
        if scroll.enabled {
            if !scroll.mouseConnected {
                Text("마우스 연결 대기 중")
            } else if !scroll.trusted {
                Button("손쉬운 사용 허용…") { scroll.requestAccess() }
            } else if !scroll.running {
                Text("스크롤 반전 시작 대기 중")
            }
        }
    }

    private var temperature: Binding<MenuTemperature> {
        Binding(get: { preferences.menuTemperature }, set: { next in
            preferences.menuTemperature = next
            model.configureMenu(preferences.configuration)
        })
    }

    @ViewBuilder private var display: some View {
        @Bindable var model = model
        Picker("온도 표시 기준", selection: temperature) {
            ForEach(MenuTemperature.allCases, id: \.self) { source in
                Text(source.label).help(source.title)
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
