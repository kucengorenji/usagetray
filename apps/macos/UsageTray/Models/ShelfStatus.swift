import SwiftUI

/// The one-line toast along the bottom of a shelf.
///
/// Carries what kind of news it is, not only the words: every toast used to
/// wear the same green tick, so "Move failed" and "Couldn't move those to
/// the Trash" looked exactly like success.
struct ShelfStatus: Identifiable, Equatable {
    enum Kind {
        case success
        case failure
        /// Neither — "nothing to paste", "still copying".
        case info
    }

    let id = UUID()
    let message: String
    let kind: Kind

    var systemImage: String {
        switch kind {
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    var tint: Color {
        switch kind {
        case .success: .green
        case .failure: .orange
        case .info: .secondary
        }
    }

    /// How long a toast stays up.
    static let duration: TimeInterval = 3
}

extension ManagedShelf {
    /// Shows `message` along the bottom of the shelf for a few seconds.
    ///
    /// Lives on the shelf rather than in `ShelfView`'s state so that things
    /// with no view to hand — ⌘V arrives through the panel — can say what
    /// happened too.
    ///
    /// Takes a localizable message, so every toast is found by the string
    /// extractor and can be translated; text that is only ever data (what a
    /// command printed) is passed as `"\(text)"`.
    func showStatus(_ message: LocalizedStringResource, kind: ShelfStatus.Kind = .success) {
        let status = ShelfStatus(message: String(localized: message), kind: kind)
        withAnimation { self.status = status }

        // Only takes down the toast it put up. Each one used to clear
        // whatever was showing when its own timer ran out, so a second
        // message inside three seconds vanished early, with the first one's.
        DispatchQueue.main.asyncAfter(deadline: .now() + ShelfStatus.duration) { [weak self] in
            guard let self, self.status?.id == status.id else { return }
            withAnimation { self.status = nil }
        }
    }
}
