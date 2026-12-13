import SwiftUI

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
