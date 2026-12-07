import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// The exact windows from one list refresh. Rows request a still when they appear.
@MainActor
final class EdgeWindowPreviewSource {
    private let windows: [CGWindowID: SCWindow]
    private var pending: Task<CGImage?, Never>?

    init(windows: [CGWindowID: SCWindow]) {
        self.windows = windows
    }

    func image(for window: EdgeRecordableWindow) async -> CGImage? {
        guard let target = windows[window.windowID],
              target.owningApplication?.processID == window.pid else { return nil }

        // A group may expose many rows at once. Submit one snapshot at a time.
        let previous = pending
        let capture = Task { @MainActor () -> CGImage? in
            _ = await previous?.value
            guard !Task.isCancelled, EdgeScreenRecorderEngine.hasScreenRecordingPermission() else { return nil }
            let frame = target.frame
            guard frame.width > 0, frame.height > 0 else { return nil }
            let scale = min(1, 512 / max(frame.width, frame.height))
            let width = max(1, Int((frame.width * scale).rounded()))
            let height = max(1, Int((frame.height * scale).rounded()))
            if #available(macOS 14, *) {
                let config = SCStreamConfiguration()
                config.width = width
                config.height = height
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                return try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: target),
                    configuration: config
                )
            } else {
                let id = window.windowID
                return await Task.detached(priority: .utility) {
                    guard let fullImage = CGWindowListCreateImage(.null, .optionIncludingWindow, id, [.boundsIgnoreFraming, .nominalResolution]),
                          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil as CGImage? }
                    context.interpolationQuality = .medium
                    context.draw(fullImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                    return context.makeImage()
                }.value
            }
        }
        pending = capture
        return await withTaskCancellationHandler {
            await capture.value
        } onCancel: {
            capture.cancel()
        }
    }
}
