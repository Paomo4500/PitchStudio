import SwiftUI

enum Theme {
    static let background = Color(red: 0.051, green: 0.052, blue: 0.069)
    static let surface = Color(red: 0.091, green: 0.092, blue: 0.122)
    static let inset = Color(red: 0.069, green: 0.069, blue: 0.094)
    static let border = Color(red: 0.159, green: 0.154, blue: 0.205)
    static let majorGrid = Color(red: 0.187, green: 0.177, blue: 0.236)
    static let naturalKey = Color(red: 0.755, green: 0.741, blue: 0.795)
    static let selectedKey = Color(red: 0.734, green: 0.666, blue: 0.944)
    static let accidentalKey = Color(red: 0.116, green: 0.102, blue: 0.151)
    static let naturalPitchRow = Color(red: 0.159, green: 0.151, blue: 0.196)
    static let accidentalPitchRow = Color(red: 0.057, green: 0.053, blue: 0.079)
    static let pitchGridLine = Color(red: 0.235, green: 0.222, blue: 0.287)
    static let text = Color(red: 0.963, green: 0.951, blue: 0.995)
    static let secondary = Color(red: 0.683, green: 0.653, blue: 0.752)
    static let tertiary = Color(red: 0.578, green: 0.551, blue: 0.652)
    static let lavender = Color(red: 0.783, green: 0.716, blue: 1)
    static let mint = Color(red: 0.660, green: 0.906, blue: 0.777)
    static let red = Color(red: 1, green: 0.433, blue: 0.499)
}

enum StudioMotion {
    static let layout = Animation.smooth(duration: 0.32)
    static let press = Animation.snappy(duration: 0.21, extraBounce: 0)
    static let fade = Animation.easeOut(duration: 0.15)
}

struct PressFeedback: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PressAppearance(pressed: configuration.isPressed, reduceMotion: reduceMotion))
    }
}

private struct PressAppearance: ViewModifier {
    let pressed: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(pressed ? 0.81 : 1)
            .scaleEffect(pressed && !reduceMotion ? 0.972 : 1)
            .animation(reduceMotion ? nil : StudioMotion.press, value: pressed)
    }
}

struct Panel: ViewModifier {
    var radius: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false)
            }
    }
}

struct StatusPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 5, height: 5).accessibilityHidden(true)
            Text(title).font(.system(size: 11, weight: .semibold)).contentTransition(.opacity)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(tint.opacity(0.10), in: Capsule())
        .animation(reduceMotion ? nil : StudioMotion.fade, value: title)
    }
}

struct TransportStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let foreground: Color
    let background: Color
    var bordered = false
    var height: CGFloat = 48

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(background, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                if bordered {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .modifier(PressAppearance(pressed: configuration.isPressed, reduceMotion: reduceMotion))
            .animation(reduceMotion ? nil : StudioMotion.fade, value: background)
    }
}
