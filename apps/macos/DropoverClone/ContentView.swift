import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 40))
                .foregroundColor(.accentColor)
            Text("Dropover Clone Shelf")
                .font(.title2)
                .bold()
            Text("Placeholder for Phase 2 Floating Shelf")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .frame(width: 260, height: 300)
    }
}
