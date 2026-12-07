// Floating panels over the map: Liquid Glass on macOS 26 and later, material + shadow before.

import SwiftUI

extension View {
    public func floatingPanel<S: Shape>(_ shape: S, shadow radius: CGFloat = 4) -> some View {
        modifier(FloatingPanel(shape: shape, radius: radius))
    }
}

private struct FloatingPanel<S: Shape>: ViewModifier {
    let shape: S
    let radius: CGFloat

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .shadow(color: .black.opacity(0.12 + radius / 100), radius: radius, y: radius / 3)
        }
    }
}

extension Animation {
    /// Short UI animation; nil (no motion) when Reduce Motion is on.
    public static func ui(_ reduceMotion: Bool, _ duration: Double = 0.22) -> Animation? {
        reduceMotion ? nil : .snappy(duration: duration)
    }
}
