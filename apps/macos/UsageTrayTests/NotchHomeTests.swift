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

    func testHomeComponentsRenderWithMixedResetGrants() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resets = [
            ResetGrant(kind: "Banked", count: 2, startsAt: nil, expiresAt: now.addingTimeInterval(3600), noExpiry: false, paused: false, usableNow: true),
            ResetGrant(kind: "Full", count: 1, startsAt: nil, expiresAt: now.addingTimeInterval(7200), noExpiry: false, paused: true, usableNow: false)
        ]
        let window = LimitWindow(label: "5-hour", kind: .fiveHour, usedPercent: 24, leftPercent: 76, resetsAt: nil, resetSinceCheck: false, elapsedPercent: nil, pace: nil, history: [])
        let account = Account(key: "test", provider: .codex, title: "Preview account", subtitle: nil, freshness: .fresh, observedAt: now,
                              live: true, instances: [], windows: [window], extras: [], resets: resets, note: nil, hint: nil, syncing: false, leftPercent: 76)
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
        let source = Source()
        let media = MediaModel(source: source, clients: nil)
        let track = NowPlaying(bundleIdentifier: "com.github.th-ch.youtube-music", title: "Preview track", artist: "YouTube Music", playbackRate: 1, isPlaying: true)
        source.onChange?(track)
        let content = VStack(spacing: 8) {
            HStack {
                UsageRingCell(gauge: gauge, resets: resets, now: now).frame(width: 70)
                UsageRingCell(gauge: emptyGauge, resets: [], now: now).frame(width: 70)
                UsageRingCell(gauge: lowGauge, resets: [], now: now).frame(width: 70)
            }
            .frame(maxWidth: .infinity)
            .notchCard()
            .frame(height: NotchHomeLayout.height)
            NotchHomeMediaBar(media: media, track: track).frame(height: NotchHomeLayout.mediaHeight)
        }
        .padding(16)
        .frame(width: 360)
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
}
