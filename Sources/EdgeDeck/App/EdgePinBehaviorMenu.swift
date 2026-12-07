import EdgeDeckCore
import SwiftUI

/// Right-click context menu for the Pin button that switches between floating overlay and
/// push-aside ("共用一屏") pin behavior. The Accessibility prompt is ONLY triggered by an explicit click.
struct EdgePinBehaviorContextMenu: ViewModifier {
    @ObservedObject var preferences: EdgeDeckPreferences
    let ensurePinned: @MainActor () -> Void

    static let helpSuffix = "右键切换：普通固定置顶 / 固定并排推开（共用一屏）"

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                preferences.pinBehaviorMode = .floatingOverlay
            } label: {
                if preferences.pinBehaviorMode == .floatingOverlay {
                    Label(EdgePinBehaviorMode.floatingOverlay.displayName, systemImage: "checkmark")
                } else {
                    Text(EdgePinBehaviorMode.floatingOverlay.displayName)
                }
            }

            Button {
                preferences.pinBehaviorMode = .pushAside
                ensurePinned()
                if EdgePushAsideManager.isAccessibilityTrusted() {
                    EdgePushAsideManager.shared.adjustFrontmostWindowNow()
                }
            } label: {
                if preferences.pinBehaviorMode == .pushAside {
                    Label(EdgePinBehaviorMode.pushAside.displayName, systemImage: "checkmark")
                } else {
                    Text(EdgePinBehaviorMode.pushAside.displayName)
                }
            }

            if !EdgePushAsideManager.isAccessibilityTrusted() {
                Divider()
                Button("前往系统设置授权辅助功能…") {
                    EdgePushAsideManager.shared.requestAccessibilityPrompt()
                }
            }
        }
    }
}

extension View {
    func edgePinBehaviorContextMenu(
        preferences: EdgeDeckPreferences,
        ensurePinned: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(EdgePinBehaviorContextMenu(preferences: preferences, ensurePinned: ensurePinned))
    }
}
