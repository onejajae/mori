import SwiftUI

enum Palette {
    static let mint = Color(nsColor: .systemMint)
    static let blue = Color(nsColor: .systemBlue)
    static let amber = Color(nsColor: .systemOrange)
    static let lilac = Color(nsColor: .systemIndigo)
    static let dim = Color.primary.opacity(0.76)
}

extension View {
    func surface(_ inset: CGFloat = 14) -> some View {
        padding(inset).frame(maxWidth: .infinity, alignment: .leading)
            // A second blur inside MenuBarExtra can mirror menu bar icons across the top.
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    func number(_ size: CGFloat = 14) -> some View {
        self.font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
    }
}
