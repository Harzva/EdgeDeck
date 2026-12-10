import EdgeDeckCore
import SwiftUI

/// A single settings entry for all logical sides. Binding is independent of
/// the edge enablement switch and survives temporarily unplugged displays.
@MainActor
struct EdgeDisplayBindingMenu: View {
    @ObservedObject var preferences: EdgeDeckPreferences
    @ObservedObject private var manager = EdgeDisplayTopologyManager.shared

    var body: some View {
        Menu {
            Button("全部恢复自动布局") {
                for side in EdgeDockSide.allCases {
                    preferences.setDisplayBinding(for: side, displayID: nil)
                }
            }
            Divider()
            ForEach([EdgeDockSide.left, .top, .right]) { side in
                let placement = manager.placement(for: side, preferences: preferences)
                let binding = preferences.displayBinding(for: side)
                Menu("\(side.displayName) · \(placement?.display.name ?? "无显示器")") {
                    Button {
                        preferences.setDisplayBinding(for: side, displayID: nil)
                    } label: {
                        if binding == nil { Label(automaticTitle(for: side), systemImage: "checkmark") }
                        else { Text(automaticTitle(for: side)) }
                    }
                    ForEach(Array(manager.topology.displays.enumerated()), id: \.element.id) { index, display in
                        Button {
                            preferences.setDisplayBinding(for: side, displayID: display.id)
                        } label: {
                            let name = displayTitle(display, index: index)
                            if binding == display.id { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                    if placement?.isUsingFallback == true {
                        Text("已绑定的屏幕未连接，暂用自动布局").foregroundStyle(.secondary)
                    }
                    if placement?.triggerVisibleFrame == nil && placement != nil {
                        Text("屏幕交界：仅通过菜单或快捷键打开").foregroundStyle(.secondary)
                    } else if placement?.hasSharedBoundary == true {
                        Text("只在外露边缘启用感应").foregroundStyle(.secondary)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "display.2")
                    .font(.system(size: 11))
                Text("多显示器布局")
                    .font(.system(size: 11))
                Spacer(minLength: 3)
                Text(manager.topology.displays.count > 1 ? "\(manager.topology.displays.count) 屏" : "自动")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .accessibilityIdentifier("edgedeck.displayTopology.bindings")
        .help("默认使用整个桌面的外边缘；可指定每条边所在的显示器。")
    }

    private func automaticTitle(for side: EdgeDockSide) -> String {
        switch side {
        case .left: return "自动 · 桌面最左侧"
        case .right: return "自动 · 桌面最右侧"
        case .top: return "自动 · 主显示器顶部"
        }
    }

    private func displayTitle(_ display: EdgeDisplayDescriptor, index: Int) -> String {
        let primary = display.isPrimary ? " · 主屏" : ""
        return "\(index + 1). \(display.name)\(primary) · \(Int(display.frame.width))×\(Int(display.frame.height))"
    }
}
