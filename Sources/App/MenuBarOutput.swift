import SwiftUI

// Compare just what the two rows and optional battery icon draw. The sensor
// name and battery status belong to the tooltip, not the image.
struct MenuPixels: Equatable {
    let degrees: Double?
    let fan: Double?
    let placement: BatteryPosition?
    let level: Int?
    let bolt: Battery.Bolt

    init(_ sample: Sample, configuration: MenuConfiguration) {
        let temperature = configuration.temperature == .cpu ? sample.cpu : sample.gpu
        degrees = temperature.flatMap { $0.isFinite ? $0.rounded(.toNearestOrEven) : nil }
        fan = sample.fanPercent?.rounded(.toNearestOrEven)
        placement = configuration.battery
        level = placement == nil ? nil : sample.battery.level
        bolt = level == nil ? .none : sample.battery.bolt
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
