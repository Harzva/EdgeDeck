import AppKit
import Combine
import EdgeDeckCore
import Foundation
import ImageIO

/// Event-driven clipboard history monitor powered exclusively by `NSWorkspace.didActivateApplicationNotification`
/// and explicit on-demand capture calls (such as drawer expansion). Zero polling timers, zero TCC permissions,
/// and strict filtering of concealed / transient / auto-generated pasteboard items.
@MainActor
public final class EdgeClipboardHistoryMonitor {
    public static let shared = EdgeClipboardHistoryMonitor()

    public let store: EdgeClipboardHistoryStore
    public private(set) var lastChangeCount: Int

    private let workspace: NSWorkspace
    private let pasteboard: NSPasteboard
    private var cancellables: Set<AnyCancellable> = []
    private var started = false
    private var lastActiveAppName: String?

    public init(
        store: EdgeClipboardHistoryStore = EdgeClipboardHistoryStore(),
        workspace: NSWorkspace = .shared,
        pasteboard: NSPasteboard = .general
    ) {
        self.store = store
        self.workspace = workspace
        self.pasteboard = pasteboard
        self.lastChangeCount = pasteboard.changeCount
    }

    public func start() {
        guard !started else { return }
        started = true
        lastChangeCount = pasteboard.changeCount
        lastActiveAppName = resolveAppName(workspace.frontmostApplication)

        workspace.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] note in
                let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor [weak self] in
                    self?.handleDidActivate(activated)
                }
            }
            .store(in: &cancellables)
    }

    public func stop() {
        cancellables.removeAll()
        started = false
        lastActiveAppName = nil
    }

    /// Synchronizes local store and pasteboard change counter after an external mutation
    /// (for example `copy_item`, `toggle_pin`, `delete_item`, or `clear_*` from the extension).
    public func syncAfterExternalMutation() {
        store.reload()
        lastChangeCount = pasteboard.changeCount
    }

    /// Inspects `NSPasteboard` only if `changeCount` changed since the last observation.
    /// Returns immediately with zero allocations when unchanged.
    @discardableResult
    public func captureIfChanged(sourceApp: String? = nil, now: Date = Date()) -> Bool {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else {
            return false
        }
        lastChangeCount = currentCount

        if hasConcealedPasteboardType() {
            return false
        }

        let resolvedSource = sourceApp ?? resolveFallbackSourceApp()

        if let rawText = pasteboard.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                store.reloadIfModifiedExternally()
                if store.recordText(trimmed, sourceApp: resolvedSource, now: now) != nil {
                    try? store.save()
                    return true
                }
                return false
            }
        }

        if let imageMeta = extractImageMetadata() {
            store.reloadIfModifiedExternally()
            if store.recordImageSummary(
                filename: imageMeta.filename,
                dimensions: imageMeta.dimensions,
                sourceApp: resolvedSource,
                now: now
            ) != nil {
                try? store.save()
                return true
            }
            return false
        }

        if let fileURLString = pasteboard.string(forType: .fileURL),
           let parsedURL = URL(string: fileURLString),
           parsedURL.isFileURL {
            store.reloadIfModifiedExternally()
            if store.recordText(parsedURL.path, sourceApp: resolvedSource, now: now) != nil {
                try? store.save()
                return true
            }
        }

        return false
    }

    private func handleDidActivate(_ activatedApp: NSRunningApplication?) {
        guard started else { return }
        let sourceBeforeSwitch = lastActiveAppName ?? resolveFallbackSourceApp()
        captureIfChanged(sourceApp: sourceBeforeSwitch)

        let nextApp = activatedApp ?? workspace.frontmostApplication
        if let nextApp, nextApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastActiveAppName = resolveAppName(nextApp)
        }
    }

    private func hasConcealedPasteboardType() -> Bool {
        if let topLevelTypes = pasteboard.types {
            if EdgeClipboardHistoryStore.containsConcealedType(topLevelTypes.map(\.rawValue)) {
                return true
            }
        }
        if let items = pasteboard.pasteboardItems {
            for item in items {
                if EdgeClipboardHistoryStore.containsConcealedType(item.types.map(\.rawValue)) {
                    return true
                }
            }
        }
        return false
    }

    private func extractImageMetadata() -> (filename: String?, dimensions: String?)? {
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
        guard let types = pasteboard.types,
              types.contains(where: { imageTypes.contains($0) }) else {
            return nil
        }

        var filename: String?
        if let fileURLString = pasteboard.string(forType: .fileURL),
           let url = URL(string: fileURLString),
           url.isFileURL {
            let candidate = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                filename = candidate
            }
        }

        var dimensions: String?
        for type in imageTypes {
            if let data = pasteboard.data(forType: type),
               let dims = readImageDimensions(from: data) {
                dimensions = dims
                break
            }
        }

        return (filename: filename, dimensions: dimensions)
    }

    private func readImageDimensions(from data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            return nil
        }
        return "\(width)×\(height)"
    }

    private func resolveFallbackSourceApp() -> String? {
        if let front = workspace.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier,
           let name = resolveAppName(front) {
            return name
        }
        return lastActiveAppName
    }

    private func resolveAppName(_ app: NSRunningApplication?) -> String? {
        guard let app else { return nil }
        let candidate = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent
        let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
