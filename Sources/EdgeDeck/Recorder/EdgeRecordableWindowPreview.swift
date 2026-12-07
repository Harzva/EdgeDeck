import SwiftUI

struct EdgeRecordableWindowPreview: View {
    let window: EdgeRecordableWindow
    let source: EdgeWindowPreviewSource

    @State private var image: CGImage?
    @State private var expanded = false

    var body: some View {
        Button {
            expanded = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.12))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 68, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(image == nil)
        .accessibilityLabel("查看「\(window.displayTitle)」的窗口预览")
        .help(image == nil ? "暂无窗口预览" : "点击放大窗口预览")
        .popover(isPresented: $expanded) {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 300, height: 200)
                    .padding(6)
                    .accessibilityLabel(window.displayTitle)
            }
        }
        .task(id: ObjectIdentifier(source)) {
            image = nil
            let still = await source.image(for: window)
            guard !Task.isCancelled else { return }
            image = still
        }
    }
}
