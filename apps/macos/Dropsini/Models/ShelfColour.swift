import SwiftUI

/// A colour to tell one shelf from another.
///
/// Dropover has "Use color to distinguish shelves", and it earns its place
/// the moment more than one shelf is open: names live inside the shelf, but
/// a colour is visible from across the screen and in the menu bar list.
///
/// Deliberately a small fixed set rather than a colour picker — six shelves
/// you can name apart at a glance beats a million you can't.
enum ShelfColour: String, CaseIterable, Identifiable, Codable {
    case graphite
    case blue
    case green
    case yellow
    case orange
    case pink
    case purple

    var id: String {
        rawValue
    }

    /// The default: no colour of its own, so a single shelf looks like the
    /// app rather than like a choice nobody made.
    static let `default` = ShelfColour.graphite

    var displayName: String {
        switch self {
        case .graphite: String(localized: "No colour")
        case .blue: String(localized: "Blue")
        case .green: String(localized: "Green")
        case .yellow: String(localized: "Yellow")
        case .orange: String(localized: "Orange")
        case .pink: String(localized: "Pink")
        case .purple: String(localized: "Purple")
        }
    }

    var tint: Color {
        switch self {
        case .graphite: .secondary
        case .blue: .blue
        case .green: .green
        case .yellow: .yellow
        case .orange: .orange
        case .pink: .pink
        case .purple: .purple
        }
    }

    /// Shown in the status menu's shelf list, where SwiftUI colours don't
    /// reach.
    var menuSymbol: String {
        switch self {
        case .graphite: "○"
        case .blue: "🔵"
        case .green: "🟢"
        case .yellow: "🟡"
        case .orange: "🟠"
        case .pink: "🩷"
        case .purple: "🟣"
        }
    }

    /// The colours a shelf can actually be told apart by — everything but
    /// the plain one.
    static var distinguishable: [ShelfColour] {
        allCases.filter(\.isTinted)
    }

    /// A colour no other shelf is using, for a shelf that has just been
    /// pinned. Pinning is how two shelves come to be on screen at once, and
    /// two identical cards are no use then.
    ///
    /// Falls back to the first colour once every one is taken: seven shelves
    /// pinned at the same time is past the point where colour is what you
    /// are navigating by.
    static func firstUnused(among taken: [ShelfColour]) -> ShelfColour {
        let used = Set(taken)
        return distinguishable.first { !used.contains($0) } ?? distinguishable[0]
    }

    /// Whether the shelf should draw a coloured edge at all.
    var isTinted: Bool {
        self != .graphite
    }
}
