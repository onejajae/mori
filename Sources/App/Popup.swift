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
        let height = PopupLayout.height(manual: model.fan.active > 0)
        Dashboard(model: model, availableHeight: PopupLayout.fittedHeight(height, in: visibleFrame))
            .background {
                PopupScreenObserver { visibleFrame = $0 }.allowsHitTesting(false)
            }
            .onAppear { model.showPopup() }
            .onDisappear { model.hidePopup() }
    }
}
