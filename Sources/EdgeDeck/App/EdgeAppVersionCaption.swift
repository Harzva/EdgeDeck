import EdgeDeckCore
import SwiftUI

/// Read the version of the running bundle instead of hard-coding a release label.
struct EdgeAppVersionCaption: View {
    let color: Color
    var body: some View {
        Text(EdgeAppUpdateEnvironment.currentAppVersionDisplay())
            .font(.system(size: 9, weight: .medium).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("edgedeck.app.version")
    }
}
