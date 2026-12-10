import AppKit
import EdgeDeckCore
import SwiftUI

/// Native header action, not a marketplace item or installed extension.
@MainActor
struct EdgeSwapVerticalDeckButton: View {
    @ObservedObject var preferences: EdgeDeckPreferences
    @State private var failure: String?

    var body: some View {
        Button {
            let coordinator = EdgeDeckCoordinator.shared
            // Visual-check previews use isolated preferences; never mutate the
            // real user's deck arrangement from a preview.
            guard coordinator.preferences === preferences else { return }
            failure = coordinator.swapVerticalDecks()
        } label: {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .medium))
        }
        .buttonStyle(EdgeIconButtonStyle(size: 24))
        .help("左右互换")
        .accessibilityLabel("左右互换")
        .accessibilityIdentifier("edgedeck.deck.swapVerticalSides")
        .popover(isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Text(failure ?? "")
                .font(.system(size: 12))
                .frame(width: 210, alignment: .leading)
                .padding(12)
        }
    }
}
