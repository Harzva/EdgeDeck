import SwiftUI

struct EdgeRecordingRecoveryView: View {
    let message: String
    let onRecordNow: (@MainActor () -> Void)?
    let onDismiss: @MainActor () -> Void

    @State private var isDismissHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .accessibilityHidden(true)

                Text("录制遇到问题")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(isDismissHovered ? 0.92 : 0.62))
                        .frame(width: 28, height: 28)
                        .background {
                            if isDismissHovered {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(.white.opacity(0.09))
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("关闭录制提示")
                .accessibilityLabel("关闭录制提示")
                .keyboardShortcut(.cancelAction)
                .onHover { isDismissHovered = $0 }
            }

            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.82))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

            if let onRecordNow {
                HStack {
                    Spacer(minLength: 0)
                    Button(action: onRecordNow) {
                        Text("直接录制")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("从当前画面开始录制")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(red: 0.075, green: 0.08, blue: 0.105).opacity(0.98))
                .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
        }
        .preferredColorScheme(.dark)
    }
}
