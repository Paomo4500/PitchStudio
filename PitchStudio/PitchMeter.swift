import SwiftUI

struct PitchMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reading: PitchReading?
    let status: String
    let statusColor: Color
    let idleText: String

    private var readingColor: Color {
        guard let reading else { return Theme.secondary }
        return abs(reading.cents) <= 5 ? Theme.mint : Theme.lavender
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("当前音高")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                StatusPill(title: status, tint: statusColor)
            }

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(reading?.name ?? "—")
                        .font(.system(size: 42, weight: .semibold, design: .rounded))
                        .tracking(-1.6)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.64)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : StudioMotion.fade, value: reading?.midi)
                        .accessibilityIdentifier("noteReading")
                    if let reading {
                        Text(String(format: "%.2f Hz", reading.frequency))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.secondary)
                    } else {
                        Text(idleText)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(reading?.displayCents ?? "—")
                            .font(.system(size: 31, weight: .medium, design: .rounded))
                            .tracking(-1.3)
                            .monospacedDigit()
                            .accessibilityIdentifier("centReading")
                        Text("¢")
                            .font(.system(size: 18, weight: .medium, design: .rounded))
                    }
                    .foregroundStyle(readingColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    Text(reading?.alignment ?? "音分")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.bottom, 1)
            }

            VStack(spacing: 2) {
                CentScale(cents: reading?.cents ?? 0, strength: reading == nil ? 0 : 1, tint: readingColor)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.075), value: reading?.cents)
                    .id(reading?.midi)
                    .frame(height: 18)
                    .accessibilityHidden(true)
                HStack {
                    Text("−50")
                    Spacer()
                    Text("0")
                    Spacer()
                    Text("+50")
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 24).fill(
                LinearGradient(colors: [Color(red: 0.125, green: 0.111, blue: 0.177), Theme.surface],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
            )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false)
        }
    }
}

private struct CentScale: View, Animatable {
    var cents: Double
    var strength: Double
    let tint: Color

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(cents, strength) }
        set { (cents, strength) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Canvas { context, size in
            let count = 41
            let segment = size.width / Double(count)
            let selected = min(40, max(0, (cents + 50) * 0.4))
            let center = 20.0

            for index in 0..<count {
                let position = Double(index)
                let x = segment * (position + 0.5)
                let focus = max(0, 1 - abs(position - selected)) * strength
                let outside = max(0, min(center, selected) - position, position - max(center, selected))
                let level = max(0, 1 - outside) * strength
                let normalHeight = position == center ? 14.0 : (index.isMultiple(of: 10) ? 12 : 8)
                let height = normalHeight + (17 - normalHeight) * focus
                let width = min(segment * 0.57, 3 + focus)
                let bar = CGRect(x: x - width / 2, y: (size.height - height) / 2, width: width, height: height)
                let path = Path(roundedRect: bar, cornerRadius: width / 2)
                context.fill(path, with: .color(Theme.majorGrid))
                context.fill(path, with: .color(tint.opacity(min(1, level * 0.58 + focus * 0.42))))
            }
        }
    }
}
