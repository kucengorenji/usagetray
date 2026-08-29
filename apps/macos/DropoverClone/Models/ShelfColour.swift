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
        case .graphite: "No colour"
        case .blue: "Blue"
        case .green: "Green"
        case .yellow: "Yellow"
        case .orange: "Orange"
        case .pink: "Pink"
        case .purple: "Purple"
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

    /// Whether the shelf should draw a coloured edge at all.
    var isTinted: Bool {
        self != .graphite
    }
}
