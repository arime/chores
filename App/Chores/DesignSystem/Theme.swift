import SwiftUI

/// The "Nocturne" palette. Dark only: `RootView` forces dark appearance.
enum Theme {
    // MARK: Ground & neutrals
    static let bg = Color(hexString: "#000000")
    static let surface = Color(hexString: "#232532")
    static let text = Color(hexString: "#e9e9ed")
    static let neutral300 = Color(hexString: "#cfd3e5")
    static let neutral500 = Color(hexString: "#9397ab")
    static let neutral600 = Color(hexString: "#75798c")
    static let neutral800 = Color(hexString: "#3f424d")
    static let neutral900 = Color(hexString: "#292b31")
    /// The text colour at 16%: the hairline every fading rule is drawn in.
    static let divider = text.opacity(0.16)

    // MARK: App accent — the parent's colour, since the parent is nobody's colour
    static let accent = Color(hexString: "#9184d9")
    /// Inline "Add …" actions, hub icons, the digits of a setup code.
    static let accent300 = Color(hexString: "#d2cefd")
    /// The selected strip cell on a parent screen: stroke and fill.
    static let accent700 = Color(hexString: "#544c84")
    static let accent900 = Color(hexString: "#2d2945")

    // MARK: Status hues (fixed, not per child)
    static let done = Color(hexString: "#3ca977")
    static let doneSoft = Color(hexString: "#a3e2bf")
    static let doneTint = done.opacity(0.18)
    static let warn = Color(hexString: "#cd9130")
    /// Destructive actions; deliberately the same as the Coral child hue.
    static let danger = Color(hexString: "#d4716b")

    // MARK: Spacing & shape
    /// Horizontal padding of every screen.
    static let screenInset: CGFloat = 22
    /// Vertical gap between the header, strip and list blocks.
    static let blockGap: CGFloat = 17
    static let cornerRadius: CGFloat = 8
}

/// A child's colour and the two darker steps of the selected-day cell.
struct ChildHue {
    let base: Color
    /// The selected cell's 1pt stroke.
    let step700: Color
    /// The selected cell's fill.
    let step900: Color

    /// Looked up by base hex; a colour outside the palette is dimmed instead.
    init(hex: String) {
        let base = Color(hexString: hex)
        if let steps = ProfilePalette.steps[hex.lowercased()] {
            self.base = base
            self.step700 = Color(hexString: steps.step700)
            self.step900 = Color(hexString: steps.step900)
        } else {
            self.base = base
            self.step700 = base.opacity(0.6)
            self.step900 = base.opacity(0.25)
        }
    }
}

/// A 1pt hairline that fades out at both ends, drawn under each row.
struct FadingRule: View {
    var ramp: CGFloat = 40

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            // The ramps cannot overlap on a rule narrower than two of them; clamp
            // so the gradient stops still ascend.
            let edge = min(ramp / width, 0.5)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Theme.divider, location: edge),
                    .init(color: Theme.divider, location: 1 - edge),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading, endPoint: .trailing)
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}
