import AppKit
import CoreTransferable
import EdgeDeckCore
import SwiftUI

struct EdgeMarketplaceProfileShareLink: View {
    let items: [EdgeExtensionItem]
    let configStore: EdgeExtensionConfigStore
    let onCopy: (Bool) -> Void

    var body: some View {
        let profile = EdgeMarketplaceProfileShareItem(items: items, configStore: configStore)
        ShareLink(
            item: profile,
            subject: Text("我的 EdgeDeck Profile"),
            preview: SharePreview(Text("我的 EdgeDeck Profile"))
        ) {
            Label("分享我的 Profile", systemImage: "square.and.arrow.up")
                .lineLimit(1)
        }
        .buttonStyle(EdgeTextActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .help("分享已安装插件和可公开的配置，右键可复制 Profile")
        .accessibilityIdentifier("edgedeck.marketplace.shareProfile")
        .contextMenu {
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                onCopy(pasteboard.setString(profile.markdown, forType: .string))
            } label: {
                Label("复制 Profile", systemImage: "doc.on.doc")
            }
        }
        .disabled(items.isEmpty)
    }
}

private struct EdgeMarketplaceProfileShareItem: Transferable {
    let items: [EdgeExtensionItem]
    let configStore: EdgeExtensionConfigStore

    var markdown: String {
        EdgePluginProfileShare.markdown(entries: items.map { item in
            EdgePluginProfileEntry(
                descriptor: item.descriptor,
                isEnabled: item.isTrusted,
                values: configStore.load(for: item.descriptor)
            )
        })
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (profile: Self) in profile.markdown })
    }
}
