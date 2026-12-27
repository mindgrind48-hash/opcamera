import SwiftUI

/// AG iPhone Camera original visual identity:
/// Deep matte obsidian titanium chrome, warm tungsten amber accents, bone-white tabular numerals.
public enum AGTheme {
    public static let obsidian = Color(red: 0.035, green: 0.035, blue: 0.043)
    public static let surface = Color(red: 0.09, green: 0.095, blue: 0.11)
    public static let surfaceElevated = Color(red: 0.14, green: 0.145, blue: 0.165)
    public static let amber = Color(red: 0.949, green: 0.690, blue: 0.310) // #F2B04F
    public static let amberSoft = Color(red: 0.949, green: 0.690, blue: 0.310).opacity(0.18)
    public static let bone = Color(red: 0.945, green: 0.922, blue: 0.875)
    public static let muted = Color(red: 0.62, green: 0.62, blue: 0.66)
    public static let danger = Color(red: 0.96, green: 0.30, blue: 0.28)
    public static let okGreen = Color(red: 0.32, green: 0.84, blue: 0.56)
    public static let glassBorder = Color.white.opacity(0.12)

    public static func readoutFont(size: CGFloat = 12, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

public struct AGGlassPillModifier: ViewModifier {
    public var highlighted: Bool = false

    public func body(content: Content) -> some View {
        content
            .background(
                Capsule(style: .continuous)
                    .fill(highlighted ? AGTheme.amber : Color.black.opacity(0.46))
                    .background(.ultraThinMaterial, in: Capsule(style: .continuous))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(highlighted ? AGTheme.amber : AGTheme.glassBorder, lineWidth: 0.8)
            )
    }
}

public extension View {
    func agGlassPill(highlighted: Bool = false) -> some View {
        modifier(AGGlassPillModifier(highlighted: highlighted))
    }
}
