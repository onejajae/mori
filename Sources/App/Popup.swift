import AppKit
import SwiftUI

enum PopupLayout {
    static let size = CGSize(width: 382, height: 372)
    static func height(manual: Bool) -> CGFloat {
        manual ? 406 : size.height
    }

    static func fittedHeight(_ preferred: CGFloat, in screen: CGRect) -> CGFloat {
        min(preferred, max(1, screen.height - 10))
    }
}

// Track the screen independently of the material used behind the dashboard.
private struct PopupScreenObserver: NSViewRepresentable {
    let update: (CGRect) -> Void

    final class Observer: NSView {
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

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) { view.update = update }
}

private struct LegacyPopupBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .withinWindow
        view.material = .hudWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct PopupContent: View {
    let model: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var visibleFrame = CGRect.infinite

    @ViewBuilder private var dashboard: some View {
        let height = PopupLayout.height(manual: model.fan.active > 0)
        let content = Dashboard(model: model, availableHeight: PopupLayout.fittedHeight(height, in: visibleFrame))
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: ContainerRelativeShape())
        } else {
            content.background {
                LegacyPopupBackdrop()
                    .overlay {
                        if !reduceTransparency {
                            scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.10)
                        }
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        dashboard
            .background {
                PopupScreenObserver { visibleFrame = $0 }.allowsHitTesting(false)
            }
            .onAppear { model.showPopup() }
            .onDisappear { model.hidePopup() }
    }
}
