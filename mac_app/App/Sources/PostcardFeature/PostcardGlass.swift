import SwiftUI

/// macOS 26 Liquid Glass capsule for toolbar controls; a material capsule on older systems.
private struct PostcardGlassCapsule: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(
                active ? .regular.tint(PostcardTheme.activePillFill).interactive() : .regular.interactive(),
                in: .capsule
            )
        } else {
            content
                .background(active ? PostcardTheme.activePillFill : PostcardTheme.secondarySurface, in: Capsule())
                .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
        }
    }
}

extension View {
    func postcardGlass(active: Bool = false) -> some View {
        modifier(PostcardGlassCapsule(active: active))
    }
}

/// Lets neighbouring glass controls blend and morph together on macOS 26.
struct PostcardGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Label used inside glass buttons and menus.
struct PostcardGlassLabel: View {
    let title: String
    let systemImage: String?
    var chevron = false
    var active = false

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(title)
            if chevron { Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6) }
        }
        .font(.callout.weight(active ? .semibold : .medium))
        .foregroundStyle(active ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Capsule())
        .postcardGlass(active: active)
    }
}
