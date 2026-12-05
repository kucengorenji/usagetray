import SwiftUI
@testable import UsageTray
@preconcurrency import UsageTrayCore
import XCTest

@MainActor
final class NotchHomeTests: XCTestCase {
    private final class Source: NowPlayingSource {
        var onChange: ((NowPlaying?) -> Void)?
        var commands: [MediaCommand] = []
        func start() {}
        func stop() {
            onChange?(nil)
        }

        func perform(_ command: MediaCommand) {
            commands.append(command)
        }
    }

    func testHomePlayerFollowsYouTubeMusicIncludingPausedTracks() {
        let source = Source()
        let media = MediaModel(source: source, clients: nil)
        XCTAssertFalse(media.hasHomeControls)
        var track = NowPlaying(bundleIdentifier: "com.github.th-ch.youtube-music", title: "Test track", playbackRate: 1, isPlaying: true)
        source.onChange?(track)
        XCTAssertTrue(media.hasHomeControls)
        track.isPlaying = false
        track.playbackRate = 0
        source.onChange?(track)
        XCTAssertTrue(media.hasHomeControls, "the user must still be able to resume from Home")
        media.previous()
        media.togglePlayPause()
        media.next()
        XCTAssertEqual(source.commands, [.previousTrack, .togglePlayPause, .nextTrack])
        source.onChange?(NowPlaying(bundleIdentifier: "com.spotify.client", title: "Other track", playbackRate: 1, isPlaying: true))
        XCTAssertFalse(media.hasHomeControls)
        source.onChange?(nil)
        XCTAssertFalse(media.hasHomeControls)
    }

    func testHomeGrowsOnlyByThePlayerRowAndFitsTheControls() {
        for rings in [0, 1, 4, 12] {
            let plain = NotchHomeLayout.size(rings: rings, showsMedia: false)
            let playing = NotchHomeLayout.size(rings: rings, showsMedia: true)
            XCTAssertEqual(playing.height - plain.height, NotchHomeLayout.mediaHeight + NotchHomeLayout.mediaSpacing)
            XCTAssertGreaterThanOrEqual(playing.width, 320)
            XCTAssertGreaterThanOrEqual(playing.width, plain.width)
        }
    }

    func testRefreshIconRendersInsideTheOpenHomeNotch() throws {
        let placement = NotchPlacement(
            displayID: 0, screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            notchRect: NSRect(x: 630, y: 868, width: 180, height: 32), isHardware: true
        )
        let model = NotchModel(
            placement: placement, tray: TrayModel(store: ShelfStore(persistence: nil)),
            media: MediaModel(source: nil, clients: nil), usage: UsageModel(),
            behaviour: NotchBehaviour(hapticsEnabled: false), appearance: .classic
        )
        model.send(.clicked)
        let panelSize = model.panelSize
        let bodyRight = Int((panelSize.width + model.bodySize.width) / 2)
        let renderer = ImageRenderer(content: NotchRootView(model: model)
            .frame(width: panelSize.width, height: panelSize.height))
        let image = try XCTUnwrap(renderer.nsImage)
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))

        let iconIsVisible = (bodyRight - 29 ..< bodyRight - 9).contains { x in
            (6 ..< Int(model.headerHeight) - 4).contains { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.alphaComponent > 0.9 && color.redComponent > 0.35
            }
        }
        if !iconIsVisible { add(XCTAttachment(image: image)) }
        XCTAssertTrue(iconIsVisible, "The refresh icon should be visible inside the right edge of the Home header")
    }

    func testHomeComponentsRenderWithMixedResetGrants() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resets = [
            ResetGrant(kind: "Banked", count: 2, startsAt: nil, expiresAt: now.addingTimeInterval(3600), noExpiry: false, paused: false, usableNow: true),
            ResetGrant(kind: "Full", count: 1, startsAt: nil, expiresAt: now.addingTimeInterval(7200), noExpiry: false, paused: true, usableNow: false)
        ]
        let window = LimitWindow(label: "5-hour", kind: .fiveHour, usedPercent: 24, leftPercent: 76, resetsAt: nil, resetSinceCheck: false, elapsedPercent: nil, pace: nil, history: [])
        let account = Account(key: "test", provider: .codex, title: "Preview account", subtitle: nil, freshness: .fresh, observedAt: now,
                              live: true, instances: [], windows: [window], extras: [], resets: resets, note: nil, noSource: false, syncing: false, leftPercent: 76, rules: [])
        let gauge = try XCTUnwrap(UsageGauge.gauges(in: [account]).first)
        var exhausted = account
        exhausted.key = "empty"
        exhausted.title = "Empty"
        exhausted.windows[0].leftPercent = 0
        exhausted.windows[0].usedPercent = 100
        var low = exhausted
        low.key = "low"
        low.title = "Low"
        low.windows[0].leftPercent = 3
        low.windows[0].usedPercent = 97
        let emptyGauge = try XCTUnwrap(UsageGauge.gauges(in: [exhausted]).first)
        let lowGauge = try XCTUnwrap(UsageGauge.gauges(in: [low]).first)
        var antigravity = account
        antigravity.key = "agy"
        antigravity.provider = .antigravity
        antigravity.title = "Antigravity"
        antigravity.windows[0].label = "Gemini Models · 5-hour"
        antigravity.windows.append(
            LimitWindow(label: "Gemini Models · Weekly", kind: .weekly, usedPercent: 30, leftPercent: 70,
                        resetsAt: nil, resetSinceCheck: false, elapsedPercent: nil, pace: nil, history: [])
        )
        antigravity.windows.append(
            LimitWindow(label: "Gemini 4 Argon Weekly Limit", kind: .weekly, usedPercent: 97, leftPercent: 3,
                        resetsAt: nil, resetSinceCheck: false, elapsedPercent: nil, pace: nil, history: [])
        )
        let agyLow = try XCTUnwrap(UsageGauge.gauges(in: [antigravity]).first)
        antigravity.windows[2].leftPercent = 0
        antigravity.windows[2].usedPercent = 100
        let agyEmpty = try XCTUnwrap(UsageGauge.gauges(in: [antigravity]).first)
        let source = Source()
        let media = MediaModel(source: source, clients: nil)
        let track = NowPlaying(bundleIdentifier: "com.github.th-ch.youtube-music", title: "Preview track", artist: "YouTube Music", playbackRate: 1, isPlaying: true)
        source.onChange?(track)
        let content = VStack(spacing: 8) {
            HStack {
                UsageRingCell(gauge: gauge, resets: resets, now: now).frame(width: 70)
                UsageRingCell(gauge: emptyGauge, resets: [], now: now).frame(width: 70)
                UsageRingCell(gauge: lowGauge, resets: [], now: now).frame(width: 70)
                UsageRingCell(gauge: agyLow, resets: [], now: now).frame(width: 70)
                UsageRingCell(gauge: agyEmpty, resets: [], now: now).frame(width: 70)
            }
            .frame(maxWidth: .infinity)
            .notchCard()
            .frame(height: NotchHomeLayout.height)
            NotchHomeMediaBar(media: media, track: track).frame(height: NotchHomeLayout.mediaHeight)
        }
        .padding(16)
        .frame(width: 470)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: "/tmp/usagetray-home-preview.png"))
        XCTAssertGreaterThan(bitmap.pixelsHigh, 300)
    }

    private struct RulesPreviewData {
        let codex: Account
        let grok: Account
        let globalRules: GlobalRules
    }

    func testUsageDetailRendersGlobalRulesAndSymlinkBadges() throws {
        let fixture = Self.rulesPreviewFixture()
        let usage = UsageModel()
        let preview = UsageDetailRulesPreview(codex: fixture.codex, grok: fixture.grok, globalRules: fixture.globalRules, usage: usage)
            .padding(20)
            .frame(width: 720)
            .background(Color(white: 0.05))
            .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: "/tmp/usagetray-usage-rules-preview.png"))
        XCTAssertGreaterThan(bitmap.pixelsWide, 1200)
    }

    private static func rulesPreviewFixture() -> RulesPreviewData {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let linkedRule = RuleCheck(
            label: "Codex CLI · work", displayPath: "~/.codex-work/AGENTS.md",
            path: "/Users/demo/.codex-work/AGENTS.md", target: "~/Developer/AgentMemoryBank/AGENTS.md",
            state: .linked, instanceId: "codex-cli:/Users/demo/.codex-work"
        )
        let missingRule = RuleCheck(
            label: "Grok CLI", displayPath: "~/.grok/AGENTS.md",
            path: "/Users/demo/.grok/AGENTS.md", target: nil,
            state: .missing, instanceId: "grok-cli:/Users/demo/.grok"
        )
        let globalRules = GlobalRules(
            canonicalPath: "/Users/demo/Developer/AgentMemoryBank/AGENTS.md",
            displayPath: "~/Developer/AgentMemoryBank/AGENTS.md",
            checks: [linkedRule, missingRule], allLinked: false, linkedCount: 1
        )
        let fiveHour = LimitWindow(
            label: "5-hour", kind: .fiveHour, usedPercent: 28, leftPercent: 72,
            resetsAt: now.addingTimeInterval(9600), resetSinceCheck: false,
            elapsedPercent: 45, pace: Pace(perHour: 8, runsOutAt: nil, lastsUntilReset: true), history: []
        )
        let weekly = LimitWindow(
            label: "Weekly", kind: .weekly, usedPercent: 52, leftPercent: 48,
            resetsAt: now.addingTimeInterval(240_000), resetSinceCheck: false,
            elapsedPercent: 60, pace: Pace(perHour: 1, runsOutAt: nil, lastsUntilReset: true), history: []
        )
        let codex = Account(
            key: "codex:1", provider: .codex, title: "work", subtitle: "ops@example.com · Team",
            freshness: .fresh, observedAt: now, live: true, instances: [],
            windows: [fiveHour, weekly], extras: [Extra(label: "Credits", detail: "12.50")],
            resets: [], note: nil, noSource: false, syncing: false, leftPercent: 48, rules: [linkedRule]
        )
        let grok = Account(
            key: "grok:1", provider: .grok, title: "Grok", subtitle: "SuperGrok plan",
            freshness: .fresh, observedAt: now, live: false, instances: [],
            windows: [weekly], extras: [], resets: [], note: nil, noSource: false,
            syncing: false, leftPercent: 48, rules: [missingRule]
        )
        return RulesPreviewData(codex: codex, grok: grok, globalRules: globalRules)
    }
}

private struct UsageDetailRulesPreview: View {
    let codex: Account
    let grok: Account
    let globalRules: GlobalRules
    let usage: UsageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Usage")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Updated 2m ago · next in 58m")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(.white.opacity(0.1)))
                    Circle()
                        .fill(Color(nsColor: .systemOrange))
                        .frame(width: 6, height: 6)
                        .offset(x: -3, y: -3)
                }
                NotchIconButton(systemName: "chart.bar.xaxis", help: "Usage Report") {}
                NotchIconButton(systemName: "arrow.clockwise", help: "Refresh Usage") {}
            }
            HStack(alignment: .top, spacing: UsageLayout.gap) {
                UsageAccountRulesBadgePreview(account: codex, usage: usage, canonical: globalRules.displayPath)
                UsageAccountRulesBadgePreview(account: grok, usage: usage, canonical: globalRules.displayPath)
            }
            HStack {
                Spacer()
                UsageRulesHoverCard(hovered: nil)
                    .content(for: .global(globalRules))
                    .padding(12)
                    .frame(width: 316, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(white: 0.11).opacity(0.97))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                    )
            }
        }
    }
}

private struct UsageAccountRulesBadgePreview: View {
    let account: Account
    let usage: UsageModel
    let canonical: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProviderLogo(provider: account.provider, size: 14)
                Text(verbatim: account.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                if let sub = account.subtitle {
                    Text(verbatim: sub)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
            }
            ForEach(Array(account.windows.enumerated()), id: \.offset) { _, win in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: win.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Text(verbatim: percentText(win.leftPercent))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(UsageLevel(left: win.leftPercent).colour)
                    }
                    Capsule()
                        .fill(.white.opacity(0.12))
                        .frame(height: 6)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(UsageLevel(left: win.leftPercent).colour)
                                .frame(width: CGFloat(win.usedPercent / 100) * 306)
                        }
                    Text(verbatim: "\(percentText(win.usedPercent)) used · Lasts until reset")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .padding(UsageLayout.cardPadding)
        .frame(width: UsageLayout.cardWidth, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.75)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(account.provider.colour)
                .frame(width: 3)
                .padding(.vertical, 14)
                .padding(.leading, 4)
        }
        .overlay(alignment: .bottomTrailing) {
            UsageAccountRulesBadge(usage: usage, checks: account.rules, canonicalDisplayPath: canonical)
                .padding(.trailing, 10)
                .padding(.bottom, 9)
        }
    }
}
