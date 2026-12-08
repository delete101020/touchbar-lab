import Foundation

public struct ClipImage: Equatable, Sendable {
    public var data: Data
    public var type: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var thumbnailPNG: Data?

    public init(data: Data, type: String, pixelWidth: Int, pixelHeight: Int, thumbnailPNG: Data? = nil) {
        self.data = data
        self.type = type
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.thumbnailPNG = thumbnailPNG
    }

    /// Identity is the image bytes, not the thumbnail.
    public static func == (a: ClipImage, b: ClipImage) -> Bool { a.data == b.data && a.type == b.type }
}

public enum ClipContent: Equatable, Sendable {
    case text(String, kind: ClipKind)
    case image(ClipImage)

    public var kind: ClipKind {
        switch self {
        case .text(_, let k): return k
        case .image: return .image
        }
    }

    /// Byte length (for logs: never log the content itself).
    public var length: Int {
        switch self {
        case .text(let s, _): return s.utf8.count
        case .image(let i): return i.data.count
        }
    }

    public var text: String? {
        if case .text(let s, _) = self { return s }
        return nil
    }

    /// De-dup identity: same text (regardless of classification) or same image bytes.
    public func sameContent(as other: ClipContent) -> Bool {
        switch (self, other) {
        case (.text(let a, _), .text(let b, _)): return a == b
        case (.image(let a), .image(let b)): return a == b
        default: return false
        }
    }
}

public struct ClipEntry: Equatable, Sendable, Identifiable {
    public let id: UUID
    public var content: ClipContent
    public var capturedAt: Date

    public init(id: UUID = UUID(), content: ClipContent, capturedAt: Date) {
        self.id = id
        self.content = content
        self.capturedAt = capturedAt
    }

    public var preview: String {
        switch content {
        case .text(let s, let k): return ClipPreview.text(for: s, kind: k)
        case .image(let i): return ClipPreview.imageLabel(pixelWidth: i.pixelWidth, pixelHeight: i.pixelHeight)
        }
    }
}

public enum PinResult: Equatable, Sendable {
    case pinned
    case unpinned
    case notPinnable   // images (v1 pins are text only)
    case pinLimit
    case notFound
}

/// In-memory history (most recent first) plus pinned snippets.
/// Recent entries are never persisted; pins are (see PinStore).
public struct ClipHistory: Sendable {
    public var capacity: Int
    public var maxImages: Int
    public var maxPins: Int
    public private(set) var recent: [ClipEntry] = []
    public private(set) var pins: [ClipEntry] = []

    public init(capacity: Int = 25, maxImages: Int = 5, maxPins: Int = 30) {
        self.capacity = capacity
        self.maxImages = maxImages
        self.maxPins = maxPins
    }

    public enum RecordResult: Equatable, Sendable {
        case added
        case movedToFront
        case matchesPin   // already pinned: not duplicated into recent
    }

    /// Records a capture. Re-copying existing content moves it to the front.
    @discardableResult
    public mutating func record(_ content: ClipContent, now: Date = Date()) -> RecordResult {
        if pins.contains(where: { $0.content.sameContent(as: content) }) { return .matchesPin }
        if let idx = recent.firstIndex(where: { $0.content.sameContent(as: content) }) {
            var e = recent.remove(at: idx)
            e.capturedAt = now
            e.content = content   // refresh classification / thumbnail
            recent.insert(e, at: 0)
            return .movedToFront
        }
        recent.insert(ClipEntry(content: content, capturedAt: now), at: 0)
        evict()
        return .added
    }

    /// Changes the size of the recent list, dropping the oldest entries if it shrank.
    public mutating func setCapacity(_ n: Int) {
        capacity = max(1, n)
        evict()
    }

    private mutating func evict() {
        // Image cap first (oldest images go), then overall capacity.
        var images = 0
        recent = recent.filter { e in
            guard case .image = e.content else { return true }
            images += 1
            return images <= maxImages
        }
        if recent.count > capacity { recent.removeLast(recent.count - capacity) }
    }

    public func entry(id: UUID) -> ClipEntry? {
        recent.first { $0.id == id } ?? pins.first { $0.id == id }
    }

    public func isPinned(_ id: UUID) -> Bool { pins.contains { $0.id == id } }

    /// Long-press: pin a recent text entry / unpin a pin (it returns to the front of recent).
    public mutating func togglePin(id: UUID, now: Date = Date()) -> PinResult {
        if let idx = pins.firstIndex(where: { $0.id == id }) {
            var e = pins.remove(at: idx)
            e.capturedAt = now
            recent.removeAll { $0.content.sameContent(as: e.content) }
            recent.insert(e, at: 0)
            evict()
            return .unpinned
        }
        guard let idx = recent.firstIndex(where: { $0.id == id }) else { return .notFound }
        guard case .text = recent[idx].content else { return .notPinnable }
        guard pins.count < maxPins else { return .pinLimit }
        let e = recent.remove(at: idx)
        pins.append(e)
        return .pinned
    }

    public mutating func clearHistory() {
        recent.removeAll()
    }

    /// Replaces pins (loading from disk).
    public mutating func setPins(_ texts: [String], now: Date = Date()) {
        pins = texts.prefix(maxPins).map {
            ClipEntry(content: .text($0, kind: ClipClassifier.classify($0)), capturedAt: now)
        }
        recent.removeAll { r in pins.contains { $0.content.sameContent(as: r.content) } }
    }

    public var pinnedTexts: [String] { pins.compactMap { $0.content.text } }

    /// Which entry (if any) has exactly this content: "r<i>" / "p<i>".
    public func slot(matching content: ClipContent) -> String? {
        if let i = recent.firstIndex(where: { $0.content.sameContent(as: content) }) { return "r\(i)" }
        if let i = pins.firstIndex(where: { $0.content.sameContent(as: content) }) { return "p\(i)" }
        return nil
    }

    /// Resolves "r<i>" / "p<i>" to an entry.
    public func entry(slot: String) -> ClipEntry? {
        guard let first = slot.first, let i = Int(slot.dropFirst()), i >= 0 else { return nil }
        switch first {
        case "r": return i < recent.count ? recent[i] : nil
        case "p": return i < pins.count ? pins[i] : nil
        default: return nil
        }
    }
}
