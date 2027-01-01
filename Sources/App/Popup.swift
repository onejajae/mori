import AppKit
import SwiftUI

enum PopupLayout {
    static let size = CGSize(width: 382, height: 372)
    static func minimumHeight(manual: Bool) -> CGFloat {
        manual ? 406 : size.height
    }

    static func availableHeight(in screen: CGRect) -> CGFloat {
        screen.isInfinite ? .infinity : max(1, screen.height - 10)
    }
}

// Observe the available screen area without drawing over the MenuBarExtra window.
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
            let changed = NSApplication.didChangeScreenParametersNotification
            NotificationCenter.default.removeObserver(self, name: changed, object: nil)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: changed, object: nil)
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

struct PopupContent: View {
    let model: Monitor
    @State private var visibleFrame = CGRect.infinite

    var body: some View {
        Dashboard(model: model, availableHeight: PopupLayout.availableHeight(in: visibleFrame))
            .background {
                PopupScreenObserver { visibleFrame = $0 }.allowsHitTesting(false)
            }
            .onChange(of: model.fan.active) { _, _ in if model.popupVisible { model.tick() } }
            .onAppear { model.showPopup() }
            .onDisappear { model.hidePopup() }
    }
}
