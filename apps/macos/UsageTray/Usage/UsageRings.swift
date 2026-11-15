import SwiftUI

/// One account on the Home tab: its 5-hour limit as the inner ring and its
/// weekly limit as the outer one, around the provider's logo, each with a
/// mark where steady use would have it by now. Under them, how much of the
/// 5-hour limit is left and whose; on them, the notch's warning sign while
/// the weekly limit is nearly gone.
struct UsageRingCell: View {
    let gauge: UsageGauge

    var body: some View {
        let colour = gauge.level.colour
        VStack(spacing: 5) {
            UsageGaugeRings(gauge: gauge)
                .overlay(ProviderLogo(provider: gauge.provider, size: gauge.outer == nil ? 20 : 17))
                .overlay(alignment: .topTrailing) {
                    if let alert = gauge.alert {
                        UsageAlertSign(level: alert, size: 13)
                            .offset(x: 3, y: -3)
                    }
                }
                .frame(width: 50, height: 50)
            VStack(spacing: 0) {
                Text(verbatim: percentText(gauge.percentLeft))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(colour)
                    .contentTransition(.numericText())
                Text(verbatim: gauge.title)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .animation(Motion.smooth, value: gauge.percentLeft)
        .help(Text(verbatim: helpText))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(gauge.title), \(gauge.window): \(percentText(gauge.percentLeft)) left"))
    }

    /// "Claude · me · 5-hour: 81% · Weekly: 60%".
    private var helpText: String {
        let rings = [gauge.inner, gauge.outer].compactMap(\.self).map { "\($0.window): \(percentText($0.percentLeft))" }
        return ([gauge.provider.displayName, gauge.title] + rings).joined(separator: " · ")
    }
}

/// The two rings: the weekly one outside, thinner, the 5-hour one inside it.
/// One ring, full size, when the account has only one of them.
private struct UsageGaugeRings: View {
    let gauge: UsageGauge

    private static let outerWidth: CGFloat = 3.5
    private static let innerWidth: CGFloat = 4.5
    private static let gap: CGFloat = 2.5

    var body: some View {
        if let outer = gauge.outer {
            ZStack {
                UsageRing(ring: outer, lineWidth: Self.outerWidth)
                UsageRing(ring: gauge.inner, lineWidth: Self.innerWidth)
                    .padding(Self.outerWidth + Self.gap)
            }
        } else {
            UsageRing(ring: gauge.inner, lineWidth: 5)
        }
    }
}

/// A weekly limit nearly gone (an orange triangle) or used up (a red
/// octagon): the same signs in the closed notch, its QuickPeek and Home.
struct UsageAlertSign: View {
    let level: UsageAlertLevel
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: level == .exhausted ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
            .font(.system(size: size, weight: .bold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.black, level.colour)
            .shadow(color: level.colour.opacity(0.6), radius: size / 3)
    }
}

extension UsageAlertLevel {
    var colour: Color {
        switch self {
        case .low: Color(nsColor: .systemOrange)
        case .exhausted: Color(nsColor: .systemRed)
        }
    }
}

/// What is left, as a ring filled clockwise from the top over a dim track,
/// with a soft glow in its colour, and a tick across it where the fill would
/// end if the limit were used evenly: a fill that stops short of the tick is
/// running out faster than the window (the bars' mark in the Usage tab).
struct UsageRing: View {
    let fraction: Double
    let expected: Double?
    let colour: Color
    var lineWidth: CGFloat = 5

    init(fraction: Double, expected: Double? = nil, colour: Color, lineWidth: CGFloat = 5) {
        self.fraction = fraction
        self.expected = expected
        self.colour = colour
        self.lineWidth = lineWidth
    }

    init(ring: UsageGauge.Ring, lineWidth: CGFloat) {
        self.init(
            fraction: ring.percentLeft / 100,
            expected: ring.expectedFraction,
            colour: UsageLevel(left: ring.percentLeft).colour,
            lineWidth: lineWidth
        )
    }

    var body: some View {
        let clamped = max(0, min(1, fraction))
        ZStack {
            Circle()
                .stroke(.white.opacity(0.1), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(
                    AngularGradient(colors: [colour.opacity(0.7), colour], center: .center, startAngle: .degrees(0), endAngle: .degrees(360 * clamped)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: colour.opacity(0.45), radius: 4)
            if let expected {
                UsagePaceTick(fraction: max(0, min(1, expected)), lineWidth: lineWidth)
            }
        }
        .padding(lineWidth / 2)
        .animation(Motion.smooth, value: clamped)
        .animation(Motion.smooth, value: expected)
    }
}

/// A short white bar across a ring's stroke, `fraction` of the way round
/// clockwise from the top.
private struct UsagePaceTick: View {
    let fraction: Double
    let lineWidth: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let radius = min(proxy.size.width, proxy.size.height) / 2
            Capsule()
                .fill(.white.opacity(0.9))
                .frame(width: 1.5, height: lineWidth + 3)
                .shadow(color: .black.opacity(0.5), radius: 1)
                .offset(y: -radius)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .rotationEffect(.degrees(360 * fraction))
        }
        .allowsHitTesting(false)
    }
}
