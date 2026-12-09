import CoreGraphics
import Foundation

/// "Restore": the frame each window had before its last move, for this session only.
/// Generic over the window key so it can be tested without Accessibility.
public struct FrameHistory<Key: Hashable> {
    /// Windows remembered at most (oldest dropped first).
    public let capacity: Int
    private var frames: [Key: CGRect] = [:]
    private var order: [Key] = []

    public init(capacity: Int = 64) { self.capacity = max(1, capacity) }

    public var count: Int { frames.count }

    /// Before a move from `from` to `to`. A move that changes nothing (the window is already
    /// there) is not recorded, so tapping the same button twice keeps the real "before".
    public mutating func recordMove(_ key: Key, from: CGRect, to: CGRect) {
        guard !WindowLayout.sameFrame(from, to) else { return }
        frames[key] = from
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > capacity { frames[order.removeFirst()] = nil }
    }

    public func previous(_ key: Key) -> CGRect? { frames[key] }

    /// The frame to restore, removed from the history (restore is a one-step undo).
    public mutating func popPrevious(_ key: Key) -> CGRect? {
        guard let f = frames.removeValue(forKey: key) else { return nil }
        order.removeAll { $0 == key }
        return f
    }

    public mutating func removeAll() {
        frames = [:]
        order = []
    }
}
