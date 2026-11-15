import SwiftUI

/// One line of text that scrolls sideways when it doesn't fit, the way
/// Dropover's summary pill shows a long shelf name — rather than cutting it
/// off with an ellipsis nobody can read past.
///
/// Text that fits sits still and is laid out exactly like a plain `Text`.
/// Text that doesn't pauses at its start, scrolls one full length, and comes
/// round again: two copies side by side, so the loop has no visible seam.
/// With Reduce Motion on it truncates like any other label.
struct MarqueeText: View {
    let text: String
    let font: Font
    /// The widest it gets. Shorter text is only as wide as itself, so a
    /// short label doesn't stretch whatever it sits in.
    let maxWidth: CGFloat
    /// Space between the end of the text and its next copy.
    var gap: CGFloat = 28
    /// Points per second — slow enough to read at.
    var speed: CGFloat = 30
    /// How long it rests at the start of each pass.
    var pause: Double = 1.4

    @State private var naturalWidth: CGFloat = 0

    private var visibleWidth: CGFloat {
        min(naturalWidth, maxWidth)
    }

    private var overflows: Bool {
        naturalWidth > maxWidth + 0.5 && !Motion.isReduced
    }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .opacity(overflows ? 0 : 1)
            // Unmeasured for the first pass, then exactly as wide as it needs.
            .frame(width: naturalWidth > 0 ? visibleWidth : nil)
            // The whole text at its own size, never shown — only measured.
            .background(
                Text(text)
                    .font(font)
                    .fixedSize()
                    .hidden()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: NaturalWidthKey.self, value: proxy.size.width)
                        }
                    ),
                alignment: .leading
            )
            .onPreferenceChange(NaturalWidthKey.self) { naturalWidth = $0 }
            .overlay(alignment: .leading) {
                if overflows {
                    MarqueeTrack(text: text, font: font, gap: gap, distance: naturalWidth + gap, speed: speed, pause: pause)
                        .frame(width: visibleWidth, alignment: .leading)
                        .clipped()
                        .mask(edgeFade)
                        // A new title starts a new pass from the beginning,
                        // not from wherever the old one had got to.
                        .id(text)
                }
            }
    }

    /// Letters dissolve at the edges instead of being sliced by them.
    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.08),
                .init(color: .black, location: 0.92),
                .init(color: .clear, location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// The moving part. Its own view so that `onAppear` — which is what starts
/// the loop — runs again whenever the title changes.
private struct MarqueeTrack: View {
    let text: String
    let font: Font
    let gap: CGFloat
    /// One full pass: the text's own width plus the gap after it.
    let distance: CGFloat
    let speed: CGFloat
    let pause: Double

    @State private var offset: CGFloat = 0

    var body: some View {
        HStack(spacing: gap) {
            Text(text)
            Text(text)
        }
        .font(font)
        .lineLimit(1)
        .fixedSize()
        .offset(x: offset)
        .onAppear {
            // The delay is part of every repetition: it rests at the start
            // each time round, which is when the second copy has become
            // indistinguishable from the first.
            withAnimation(.linear(duration: Double(distance / speed)).delay(pause).repeatForever(autoreverses: false)) {
                offset = -distance
            }
        }
    }
}

private struct NaturalWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
