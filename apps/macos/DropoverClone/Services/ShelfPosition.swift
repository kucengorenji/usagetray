import Foundation

/// Where a shelf appears when it is summoned.
///
/// Dropover offers the same set — near the cursor, any of the four corners,
/// or the centre. "Near cursor" is contextual: it follows the gesture, and a
/// drop on the menu bar icon or the notch still hangs off whatever was
/// dropped on. Every other choice means *always here*, and the anchor is
/// ignored.
enum ShelfPosition: String, CaseIterable, Identifiable {
    case nearCursor
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case centre

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .nearCursor: "Wherever I'm working"
        case .topLeft: "Top left corner"
        case .topRight: "Top right corner"
        case .bottomLeft: "Bottom left corner"
        case .bottomRight: "Bottom right corner"
        case .centre: "Middle of the screen"
        }
    }

    /// True for the one placement that follows the gesture.
    var followsTheGesture: Bool {
        self == .nearCursor
    }

    /// How the panel should place itself. `contextual` is what the caller
    /// would have used on its own — beside the cursor for a summon, below
    /// the icon for a drop — and is honoured only by `.nearCursor`.
    func placement(contextual: PanelPlacement) -> PanelPlacement {
        switch self {
        case .nearCursor: contextual
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        case .centre: .centre
        }
    }
}
