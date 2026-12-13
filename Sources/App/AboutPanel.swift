import AppKit

enum AboutPanel {
    static func credits(for license: URL) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return NSAttributedString(string: "오픈소스 라이선스", attributes: [
            .link: license, .font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style
        ])
    }

    @MainActor static func show() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let license = Bundle.main.url(forResource: "Licenses", withExtension: "txt") {
            options[.credits] = credits(for: license)
        }
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
}
