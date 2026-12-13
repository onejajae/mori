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
