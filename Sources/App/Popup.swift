import AppKit
import SwiftUI

enum PopupLayout {
    static let size = CGSize(width: 382, height: 418)
    static func height(page: Page, manual: Bool) -> CGFloat {
        page == .home && manual ? 452 : size.height
    }

    static func fittedHeight(_ preferred: CGFloat, in screen: CGRect) -> CGFloat {
        min(preferred, max(1, screen.height - 10))
    }
}

struct PopupHeight: PreferenceKey {
    static let defaultValue = PopupLayout.size.height
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

enum BatteryPosition: String, CaseIterable {
    case left, right

    var label: String { self == .left ? "왼쪽" : "오른쪽" }
}

// Both the menu bar label and settings observe the same defaults directly.
struct MenuBarPreferences: DynamicProperty {
    @AppStorage var menuTemperature: MenuTemperature
    @AppStorage var showBattery: Bool
    @AppStorage var batteryPosition: BatteryPosition

    init(store: UserDefaults = .standard) {
        if store.string(forKey: "menuTemperature") == "higher" {
            store.set(MenuTemperature.cpu.rawValue, forKey: "menuTemperature")
        }
        // Match the original stored strings even if the current labels change.
        switch store.string(forKey: "batteryPosition") {
        case "왼쪽": store.set(BatteryPosition.left.rawValue, forKey: "batteryPosition")
        case "오른쪽": store.set(BatteryPosition.right.rawValue, forKey: "batteryPosition")
        default: break
        }
        // Older versions stored battery visibility in the list of visible metrics.
        let legacyVisibility = store.stringArray(forKey: "metrics")?.contains("battery") ?? true
        _menuTemperature = AppStorage(wrappedValue: .cpu, "menuTemperature", store: store)
        _showBattery = AppStorage(wrappedValue: legacyVisibility, "showBattery", store: store)
        _batteryPosition = AppStorage(wrappedValue: .right, "batteryPosition", store: store)
    }

    var configuration: MenuConfiguration {
        MenuConfiguration(temperature: menuTemperature, battery: batteryPlacement)
    }

    var batteryPlacement: BatteryPosition? {
        get { showBattery ? batteryPosition : nil }
        nonmutating set {
            if let side = newValue, side != batteryPosition { batteryPosition = side }
            if showBattery != (newValue != nil) { showBattery = newValue != nil }
        }
    }
}

// MenuBarExtra can recreate buttons when screens or Spaces change. Do not
// retain their windows or walk the popup's view tree on every sensor update.
@MainActor final class StatusButtonCache {
    private let buttons = NSHashTable<NSStatusBarButton>.weakObjects()

    func invalidate() { buttons.removeAllObjects() }

    func resolve(in windows: @autoclosure () -> [NSWindow]) -> [NSStatusBarButton] {
        let attached = buttons.allObjects.filter { $0.window != nil }
        if !attached.isEmpty { return attached }
        let found = windows().compactMap { StatusInteraction.button(in: $0.contentView) }
        for button in found { buttons.add(button) }
        return found
    }
}

// Only an image change invalidates the SwiftUI menu label. AppKit receives
// tooltip and VoiceOver changes independently on the main queue.
@MainActor @Observable final class MenuBarOutput {
    private let buttons = StatusButtonCache()
    @ObservationIgnored private(set) var sample: Sample
    @ObservationIgnored private(set) var configuration: MenuConfiguration
    @ObservationIgnored private var popupVisible = false
    @ObservationIgnored private(set) var details: String
    private(set) var image: NSImage

    init(configuration: MenuConfiguration = MenuConfiguration()) {
        let initial = Sample()
        self.configuration = configuration
        sample = initial
        let metrics = configuration.orderedMetrics
        image = StatusArt.image(metrics, initial)
        details = Self.description(metrics, initial)
    }

    private static func description(_ metrics: [Metric], _ sample: Sample) -> String {
        metrics.map { metric in
            let state = metric == .battery ? " (" + sample.battery.state + ")" : ""
            return metric.label + " " + metric.display(sample).1 + state
        }.joined(separator: "  ·  ")
    }

    @discardableResult
    func update(_ next: Sample, configuration newConfig: MenuConfiguration) -> Bool {
        let redraw = MenuPixels(next, configuration: newConfig) != MenuPixels(sample, configuration: configuration)
        let describe = redraw || configuration.temperature != newConfig.temperature ||
            (newConfig.battery != nil && sample.battery.state != next.battery.state)
        sample = next
        configuration = newConfig
        guard describe else { return false }

        let metrics = newConfig.orderedMetrics
        if redraw { image = StatusArt.image(metrics, next) }
        let text = Self.description(metrics, next)
        if text != details {
            details = text
            updateHelp()
        }
        return redraw
    }

    func setPopupVisible(_ visible: Bool) {
        popupVisible = visible
        updateHelp()
    }

    func updateHelp(reset: Bool = false) {
        if reset { buttons.invalidate() }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for button in buttons.resolve(in: NSApp.windows) {
                button.toolTip = popupVisible ? nil : "Mori  ·  " + details
                button.setAccessibilityLabel("Mori")
                button.setAccessibilityValue(details)
            }
        }
    }
}

struct MenuBarLabel: View {
    let model: Monitor
    var preferences: MenuBarPreferences

    init(model: Monitor) {
        self.model = model
        preferences = MenuBarPreferences(store: model.store)
    }

    var body: some View {
        Image(nsImage: model.menu.image)
            .accessibilityLabel("Mori")
            .accessibilityValue(model.menu.details)
            .onChange(of: preferences.configuration, initial: true) { _, next in
                model.configureMenu(next)
            }
            .onAppear { model.menu.updateHelp(reset: true) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                model.menu.updateHelp(reset: true)
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
                model.menu.updateHelp(reset: true)
            }
    }
}

// Blur the window's own glass uniformly so reflected menu bar glyphs disappear
// while the desktop tint and the system window rim remain visible.
private struct PopupBackdrop: NSViewRepresentable {
    let update: (CGRect) -> Void

    final class Observer: NSVisualEffectView {
        var update: ((CGRect) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.allowsToolTipsWhenApplicationIsInactive = true
            for name in [NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification] {
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
                guard let window else { continue }
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: window)
            }
            refresh()
        }

        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let screen = window?.screen else { return }
                update?(screen.visibleFrame)
            }
        }
    }

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.blendingMode = .withinWindow
        view.material = .hudWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: Observer, context: Context) { view.update = update }
}

struct PopupContent: View {
    let model: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var height = PopupLayout.size.height
    @State private var visibleFrame = CGRect.infinite

    var body: some View {
        Dashboard(model: model, availableHeight: PopupLayout.fittedHeight(height, in: visibleFrame))
            .background {
                PopupBackdrop { visibleFrame = $0 }
                    .overlay {
                        if !reduceTransparency {
                            // Compensate for the HUD material's dark and light tints.
                            scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.10)
                        }
                    }
                    .allowsHitTesting(false)
            }
            .onPreferenceChange(PopupHeight.self) { height = $0 }
            .onAppear { model.showPopup() }
            .onDisappear { model.hidePopup() }
    }
}

@MainActor enum StatusInteraction {
    static func isSecondary(_ event: NSEvent) -> Bool {
        event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    }

    static func button(in view: NSView?) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for child in view?.subviews ?? [] {
            if let button = button(in: child) { return button }
        }
        return nil
    }

    static func present(for button: NSStatusBarButton, scroll: ScrollEngine) {
        guard let view = button.window?.contentView else { return }
        let menu = makeContextMenu(scroll: scroll)
        let origin = NSPoint(x: view.bounds.minX, y: view.isFlipped ? view.bounds.maxY : view.bounds.minY)
        button.highlight(true)
        defer { button.highlight(false) }
        menu.popUp(positioning: nil, at: origin, in: view)
    }

    static func makeContextMenu(scroll: ScrollEngine) -> NSMenu {
        let menu = NSMenu()
        let reverse = NSMenuItem(title: "스크롤 반전", action: #selector(ScrollEngine.toggleReversal(_:)), keyEquivalent: "")
        reverse.target = scroll
        reverse.state = scroll.enabled ? .on : .off
        menu.addItem(reverse)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Mori 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        return menu
    }
}
