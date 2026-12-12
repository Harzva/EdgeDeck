import Combine
import Foundation

/// A lightweight user-defined tag for organizing screenshots and imported images.
public struct EdgeScreenshotTag: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var colorHex: String
    public let createdAt: Date
    public var lastUsedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        colorHex: String,
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt ?? createdAt
    }
}

/// Pure selection and importance helpers shared across Screenshot Shelf UI and tests.
public struct EdgeScreenshotSelectionHelper: Sendable {
    /// Returns the inclusive set of IDs between `anchorID` and `targetID` in `orderedIDs`.
    /// Falls back to `[targetID]` when `anchorID` is missing or either ID is not present in `orderedIDs`.
    public static func rangeSelection(
        orderedIDs: [String],
        anchorID: String?,
        targetID: String
    ) -> Set<String> {
        guard let anchorID,
              let anchorIndex = orderedIDs.firstIndex(of: anchorID),
              let targetIndex = orderedIDs.firstIndex(of: targetID) else {
            return [targetID]
        }
        let lower = min(anchorIndex, targetIndex)
        let upper = max(anchorIndex, targetIndex)
        return Set(orderedIDs[lower...upper])
    }

    /// Returns true when an item is pinned or carries at least one tag.
    public static func isImportant(isPinned: Bool, tagIDs: Set<String>) -> Bool {
        isPinned || !tagIDs.isEmpty
    }
}

/// Lightweight, on-demand local JSON persistence for screenshot tags and optional manual notes.
/// Strictly zero background timers, zero file watchers, zero OCR, and zero TCC folder access.
@MainActor
public final class EdgeScreenshotTagStore: ObservableObject {
    public static let shared = EdgeScreenshotTagStore()

    nonisolated public static let paletteHexes: [String] = [
        "#5B7CFA",
        "#34C759",
        "#FF9F0A",
        "#BF5AF2",
        "#FF375F",
        "#32ADE6",
        "#AC8E68",
    ]

    public let storageURL: URL

    @Published public private(set) var tags: [EdgeScreenshotTag] = []
    @Published public private(set) var itemTagIDsByPath: [String: Set<String>] = [:]
    @Published public private(set) var notesByPath: [String: String] = [:]
    @Published public private(set) var lastUndoDescription: String? = nil

    private struct UndoSnapshot: Sendable {
        let description: String
        let tags: [EdgeScreenshotTag]
        let itemTagIDsByPath: [String: Set<String>]
    }

    private struct PersistedPayload: Codable, Sendable {
        var version: Int = 1
        var tags: [EdgeScreenshotTag] = []
        var itemTagIDsByPath: [String: [String]] = [:]
        var notesByPath: [String: String] = [:]
    }

    private var undoSnapshot: UndoSnapshot?
    private var locationObserver: AnyCancellable?

    public init(storageURL: URL? = nil, paths: EdgeAppPaths = .shared) {
        if let storageURL {
            self.storageURL = storageURL.standardizedFileURL
        } else {
            self.storageURL = paths.baseURL.appendingPathComponent("Screenshots", isDirectory: true)
                .appendingPathComponent("screenshot-tags.json", isDirectory: false)
                .standardizedFileURL
        }
        loadFromDisk()
        locationObserver = NotificationCenter.default.publisher(for: .edgeMediaLocationDidChange)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.undoSnapshot = nil
                    self?.lastUndoDescription = nil
                    self?.loadFromDisk()
                }
            }
    }

    // MARK: - Tag Lifecycle

    /// Creates a new tag with a trimmed name. Rejects empty names.
    /// Case-insensitive duplicates return the existing tag without duplicating.
    @discardableResult
    public func createTag(name: String, colorHex: String? = nil) -> EdgeScreenshotTag? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        if let existing = tags.first(where: {
            $0.name.localizedCaseInsensitiveCompare(trimmedName) == .orderedSame
        }) {
            return existing
        }

        let resolvedColor: String
        if let explicitColor = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitColor.isEmpty {
            resolvedColor = explicitColor
        } else {
            resolvedColor = nextCuratedColorHex()
        }

        let now = Date()
        let tag = EdgeScreenshotTag(
            id: UUID().uuidString,
            name: trimmedName,
            colorHex: resolvedColor,
            createdAt: now,
            lastUsedAt: now
        )
        tags.append(tag)
        tags = Self.sortedTags(tags)
        saveToDisk()
        return tag
    }

    /// Renames an existing tag. Rejects empty names or case-insensitive collisions with another tag.
    @discardableResult
    public func renameTag(id: String, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let index = tags.firstIndex(where: { $0.id == id }) else { return false }

        let collidesWithOther = tags.contains {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !collidesWithOther else { return false }

        tags[index].name = trimmed
        tags = Self.sortedTags(tags)
        saveToDisk()
        return true
    }

    /// Removes a tag definition and strips its associations from all items without touching image files.
    /// Records a single-level undo snapshot.
    public func deleteTag(id: String) {
        guard let index = tags.firstIndex(where: { $0.id == id }) else { return }
        let tagName = tags[index].name
        recordUndoSnapshot(description: "删除标签「\(tagName)」")

        tags.remove(at: index)
        var updatedAssociations: [String: Set<String>] = [:]
        for (path, var tagIDs) in itemTagIDsByPath {
            tagIDs.remove(id)
            if !tagIDs.isEmpty {
                updatedAssociations[path] = tagIDs
            }
        }
        itemTagIDsByPath = updatedAssociations
        saveToDisk()
    }

    // MARK: - Item Tagging

    /// Idempotently attaches `tagID` to every normalized path in `itemPaths`.
    /// Updates `lastUsedAt` and records an undo snapshot when at least one association is added.
    @discardableResult
    public func addTag(id tagID: String, to itemPaths: [String]) -> (added: Int, existing: Int) {
        guard let tagIndex = tags.firstIndex(where: { $0.id == tagID }) else {
            return (0, 0)
        }
        let normalizedPaths = uniqueNormalizedPaths(from: itemPaths)
        guard !normalizedPaths.isEmpty else {
            return (0, 0)
        }

        var toAdd: [String] = []
        var existingCount = 0
        for path in normalizedPaths {
            if itemTagIDsByPath[path]?.contains(tagID) == true {
                existingCount += 1
            } else {
                toAdd.append(path)
            }
        }

        if !toAdd.isEmpty {
            let tagName = tags[tagIndex].name
            recordUndoSnapshot(description: "为 \(toAdd.count) 张图片添加标签「\(tagName)」")
            for path in toAdd {
                itemTagIDsByPath[path, default: []].insert(tagID)
            }
        }

        let now = Date()
        let latestUsed = tags.map(\.lastUsedAt).max() ?? .distantPast
        tags[tagIndex].lastUsedAt = max(now, latestUsed.addingTimeInterval(0.001))
        tags = Self.sortedTags(tags)
        saveToDisk()

        return (added: toAdd.count, existing: existingCount)
    }

    /// Removes `tagID` from every normalized path in `itemPaths` that currently has it.
    /// Records an undo snapshot when at least one association is removed.
    @discardableResult
    public func removeTag(id tagID: String, from itemPaths: [String]) -> Int {
        let normalizedPaths = uniqueNormalizedPaths(from: itemPaths)
        guard !normalizedPaths.isEmpty else { return 0 }

        let matchingPaths = normalizedPaths.filter { itemTagIDsByPath[$0]?.contains(tagID) == true }
        guard !matchingPaths.isEmpty else { return 0 }

        let tagName = tags.first(where: { $0.id == tagID })?.name ?? tagID
        recordUndoSnapshot(description: "从 \(matchingPaths.count) 张图片移除标签「\(tagName)」")

        for path in matchingPaths {
            guard var set = itemTagIDsByPath[path] else { continue }
            set.remove(tagID)
            if set.isEmpty {
                itemTagIDsByPath.removeValue(forKey: path)
            } else {
                itemTagIDsByPath[path] = set
            }
        }

        saveToDisk()
        return matchingPaths.count
    }

    /// If every normalized path currently has `tagID`, removes it from all and returns `false`;
    /// otherwise adds `tagID` to all and returns `true`.
    @discardableResult
    public func toggleTag(id tagID: String, for itemPaths: [String]) -> Bool {
        let normalizedPaths = uniqueNormalizedPaths(from: itemPaths)
        guard !normalizedPaths.isEmpty,
              tags.contains(where: { $0.id == tagID }) else {
            return false
        }

        let allHaveTag = normalizedPaths.allSatisfy { itemTagIDsByPath[$0]?.contains(tagID) == true }
        if allHaveTag {
            _ = removeTag(id: tagID, from: normalizedPaths)
            return false
        } else {
            _ = addTag(id: tagID, to: normalizedPaths)
            return true
        }
    }

    // MARK: - Queries

    public func tags(for itemPath: String) -> [EdgeScreenshotTag] {
        let ids = tagIDs(for: itemPath)
        guard !ids.isEmpty else { return [] }
        return tags.filter { ids.contains($0.id) }
    }

    public func tagIDs(for itemPath: String) -> Set<String> {
        let normalized = Self.normalizePath(itemPath)
        guard !normalized.isEmpty else { return [] }
        return itemTagIDsByPath[normalized] ?? []
    }

    public func isTagged(_ itemPath: String) -> Bool {
        !tagIDs(for: itemPath).isEmpty
    }

    public func count(for tagID: String, in validPaths: Set<String>? = nil) -> Int {
        if let validPaths {
            let normalizedValid = Set(validPaths.map(Self.normalizePath).filter { !$0.isEmpty })
            var total = 0
            for (path, ids) in itemTagIDsByPath where normalizedValid.contains(path) && ids.contains(tagID) {
                total += 1
            }
            return total
        }
        var total = 0
        for ids in itemTagIDsByPath.values where ids.contains(tagID) {
            total += 1
        }
        return total
    }

    // MARK: - Optional Manual Notes & Cleanup

    public func note(for itemPath: String) -> String? {
        let normalized = Self.normalizePath(itemPath)
        guard !normalized.isEmpty else { return nil }
        return notesByPath[normalized]
    }

    public func setNote(_ note: String?, for itemPath: String) {
        let normalized = Self.normalizePath(itemPath)
        guard !normalized.isEmpty else { return }

        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            if notesByPath.removeValue(forKey: normalized) != nil {
                saveToDisk()
            }
        } else if notesByPath[normalized] != trimmed {
            notesByPath[normalized] = trimmed
            saveToDisk()
        }
    }

    public func removeAssociations(for itemPath: String) {
        let normalized = Self.normalizePath(itemPath)
        guard !normalized.isEmpty else { return }

        let removedTags = itemTagIDsByPath.removeValue(forKey: normalized) != nil
        let removedNote = notesByPath.removeValue(forKey: normalized) != nil
        if removedTags || removedNote {
            saveToDisk()
        }
    }

    // MARK: - Single-Level Undo

    /// Restores the single-level previous snapshot of `tags` and `itemTagIDsByPath`,
    /// saves atomically, clears the undo snapshot, and returns the undone action description.
    @discardableResult
    public func undoLastTagAction() -> String? {
        guard let snapshot = undoSnapshot else { return nil }
        tags = Self.sortedTags(snapshot.tags)
        itemTagIDsByPath = snapshot.itemTagIDsByPath
        undoSnapshot = nil
        lastUndoDescription = nil
        saveToDisk()
        return snapshot.description
    }

    // MARK: - Path & Sorting Helpers

    nonisolated public static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func uniqueNormalizedPaths(from rawPaths: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(rawPaths.count)
        for raw in rawPaths {
            let normalized = Self.normalizePath(raw)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }

    private func nextCuratedColorHex() -> String {
        var usageCounts: [String: Int] = [:]
        for tag in tags {
            usageCounts[tag.colorHex.uppercased(), default: 0] += 1
        }
        var bestColor = Self.paletteHexes[0]
        var bestCount = Int.max
        for hex in Self.paletteHexes {
            let count = usageCounts[hex.uppercased(), default: 0]
            if count < bestCount {
                bestCount = count
                bestColor = hex
            }
        }
        return bestColor
    }

    private func recordUndoSnapshot(description: String) {
        undoSnapshot = UndoSnapshot(
            description: description,
            tags: tags,
            itemTagIDsByPath: itemTagIDsByPath
        )
        lastUndoDescription = description
    }

    private static func sortedTags(_ list: [EdgeScreenshotTag]) -> [EdgeScreenshotTag] {
        list.sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              !data.isEmpty else {
            return
        }

        let decoder = Self.makeJSONDecoder()
        guard let payload = try? decoder.decode(PersistedPayload.self, from: data) else {
            return
        }

        let loadedTags = Self.sortedTags(payload.tags)
        let validTagIDs = Set(loadedTags.map(\.id))

        var normalizedMap: [String: Set<String>] = [:]
        for (rawPath, rawIDs) in payload.itemTagIDsByPath {
            let normalized = Self.normalizePath(rawPath)
            guard !normalized.isEmpty else { continue }
            let filtered = Set(rawIDs).intersection(validTagIDs)
            if !filtered.isEmpty {
                normalizedMap[normalized, default: []].formUnion(filtered)
            }
        }

        var normalizedNotes: [String: String] = [:]
        for (rawPath, rawNote) in payload.notesByPath {
            let normalized = Self.normalizePath(rawPath)
            let trimmed = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty, !trimmed.isEmpty else { continue }
            normalizedNotes[normalized] = trimmed
        }

        tags = loadedTags
        itemTagIDsByPath = normalizedMap
        notesByPath = normalizedNotes
    }

    private func saveToDisk() {
        var encodedMap: [String: [String]] = [:]
        encodedMap.reserveCapacity(itemTagIDsByPath.count)
        for (path, ids) in itemTagIDsByPath where !ids.isEmpty {
            encodedMap[path] = ids.sorted()
        }

        let payload = PersistedPayload(
            version: 1,
            tags: tags,
            itemTagIDsByPath: encodedMap,
            notesByPath: notesByPath
        )

        let encoder = Self.makeJSONEncoder()
        guard let data = try? encoder.encode(payload) else { return }

        let parentDir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }

    private static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatted = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            try container.encode(formatted)
        }
        return encoder
    }

    private static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                if let parsed = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                    return parsed
                }
                if let parsed = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: false)) {
                    return parsed
                }
            }
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSinceReferenceDate: seconds)
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid date format in screenshot-tags.json"
            )
        }
        return decoder
    }
}
