import AppKit
import ServiceManagement

// Rebuild on each secondary click so checks and permission state reflect external changes.
@MainActor enum SettingsMenu {
    static func make(for model: Monitor) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addScrolling(to: menu, scroll: model.scroll)
        menu.addItem(.separator())
        addDisplay(to: menu, model: model)
        menu.addItem(.separator())
        addLogin(to: menu, login: model.loginItem)
        addFanAccess(to: menu, fan: model.fan)
        menu.addItem(.separator())
        menu.addCommand("Mori 정보") { AboutPanel.show() }
        let quit = menu.addItem(withTitle: "Mori 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        return menu
    }

    private static func addScrolling(to menu: NSMenu, scroll: ScrollEngine) {
        scroll.reconcile()
        let reverse = menu.addItem(withTitle: "스크롤 반전", action: #selector(ScrollEngine.toggleReversal(_:)), keyEquivalent: "")
        reverse.target = scroll
        reverse.state = scroll.enabled ? .on : .off
        reverse.toolTip = "트랙패드 제외"
        if scroll.enabled {
            if !scroll.trusted {
                menu.addCommand("손쉬운 사용 허용…") { scroll.requestAccess() }
            }
            if scroll.conflict {
                menu.addNotice("Scroll Reverser 종료 필요")
            } else if scroll.trusted && !scroll.running {
                menu.addNotice("마우스 연결 대기 중")
            }
        }
        let steps = menu.addSubmenu("휠 한 칸 이동량", enabled: scroll.enabled)
        for step in 0...30 {
            steps.addCommand(step == 0 ? "시스템 기본" : "\(step)줄", checked: scroll.wheelStep == step) {
                scroll.wheelStep = step
            }
        }
    }

    private static func addDisplay(to menu: NSMenu, model: Monitor) {
        let preferences = MenuBarPreferences(store: model.store)
        let temperature = menu.addSubmenu("온도 표시 기준")
        for source in MenuTemperature.allCases {
            temperature.addCommand(source.label, checked: preferences.menuTemperature == source) {
                preferences.menuTemperature = source
                model.configureMenu(preferences.configuration)
            }.toolTip = source.title
        }

        let battery = menu.addSubmenu("배터리 표시")
        for side: BatteryPosition? in [nil, .left, .right] {
            battery.addCommand(side?.label ?? "끔", checked: preferences.batteryPlacement == side) {
                preferences.batteryPlacement = side
                model.configureMenu(preferences.configuration)
            }
        }

        let interval = menu.addSubmenu("갱신 주기")
        for seconds in Monitor.intervals {
            interval.addCommand("\(seconds)초", checked: model.interval == seconds) {
                if model.interval != seconds { model.interval = seconds }
            }
        }
    }

    private static func addLogin(to menu: NSMenu, login: LoginItem) {
        login.refresh()
        menu.addCommand("로그인 시 시작", checked: login.enabled) {
            login.setEnabled(!login.enabled)
        }
        if login.status == .requiresApproval {
            menu.addCommand("로그인 승인 대기 · 설정 열기…") { login.setEnabled(true) }
        }
        if !login.warning.isEmpty { menu.addNotice(login.warning) }
    }

    private static func addFanAccess(to menu: NSMenu, fan: FanClient) {
        fan.refresh()
        let access = menu.addSubmenu("팬 제어 권한")
        if fan.status == .requiresApproval { access.addNotice("승인 대기") }
        if fan.status == .enabled || fan.status == .requiresApproval {
            access.addCommand("시스템 설정 열기…") { SMAppService.openSystemSettingsLoginItems() }
            access.addItem(.separator())
            access.addCommand(fan.active == 0 ? "권한 해제" : "자동 모드에서 해제 가능") {
                fan.remove()
            }.isEnabled = fan.active == 0 && !fan.busy
        } else {
            access.addNotice("수동 모드 선택 시 요청")
        }
    }
}

@MainActor private final class MenuCommand: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func performCommand(_ sender: NSMenuItem) { action() }
}

@MainActor private extension NSMenu {
    @discardableResult
    func addCommand(_ title: String, checked: Bool = false, action: @escaping () -> Void) -> NSMenuItem {
        let command = MenuCommand(action)
        let item = addItem(withTitle: title, action: #selector(MenuCommand.performCommand(_:)), keyEquivalent: "")
        item.target = command
        item.representedObject = command // NSMenuItem.target is weak.
        item.state = checked ? .on : .off
        return item
    }

    func addSubmenu(_ title: String, enabled: Bool = true) -> NSMenu {
        let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        item.submenu = menu
        item.isEnabled = enabled
        return menu
    }

    func addNotice(_ title: String) {
        addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
    }
}
