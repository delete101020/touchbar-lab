import Foundation

public struct TodayTask: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    public var done: Bool

    public init(id: UUID = UUID(), text: String, done: Bool = false) {
        self.id = id
        self.text = text
        self.done = done
    }
}

/// Today's short task list. Pure value type; the day is a `YYYY-MM-DD` stamp.
public struct TodayList: Codable, Equatable, Sendable {
    public static let maxTextLength = 200

    public var day: String
    public var tasks: [TodayTask]

    public init(day: String, tasks: [TodayTask] = []) {
        self.day = day
        self.tasks = tasks
    }

    public var total: Int { tasks.count }
    public var doneCount: Int { tasks.filter(\.done).count }

    public func isFull(max: Int) -> Bool { tasks.count >= max }

    public enum AddResult: Equatable, Sendable {
        case added(UUID)
        case empty
        case full
    }

    /// Adds an undone task at the end (text reduced to one line, at most `maxTextLength`).
    @discardableResult
    public mutating func add(_ text: String, max: Int) -> AddResult {
        guard let t = NoteFormat.singleLine(text, maxLength: Self.maxTextLength) else { return .empty }
        guard !isFull(max: max) else { return .full }
        let task = TodayTask(text: t)
        tasks.append(task)
        return .added(task.id)
    }

    /// Flips done; returns the new state, or nil if there is no such task.
    @discardableResult
    public mutating func toggle(_ id: UUID) -> Bool? {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        tasks[i].done.toggle()
        return tasks[i].done
    }

    @discardableResult
    public mutating func delete(_ id: UUID) -> TodayTask? {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        return tasks.remove(at: i)
    }

    /// `t0`, `t1`, … (debug slots, snapshot keys).
    public func task(slot: String) -> TodayTask? {
        guard slot.hasPrefix("t"), let i = Int(slot.dropFirst()), tasks.indices.contains(i) else { return nil }
        return tasks[i]
    }

    /// The list as it should be on `day`. Same day: unchanged. Another day: done tasks are
    /// dropped and undone ones kept (`carryOver`) or dropped too. Going back in time (clock
    /// change) is treated like a new day as well, so a stale date never sticks.
    public func rolledOver(to day: String, carryOver: Bool) -> TodayList {
        guard day != self.day else { return self }
        return TodayList(day: day, tasks: carryOver ? tasks.filter { !$0.done } : [])
    }
}

/// The clock and calendar the task list and notes run on (injected for tests).
public struct DayClock: Sendable {
    public var now: @Sendable () -> Date
    public var calendar: Calendar

    public init(now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.now = now
        self.calendar = calendar
    }

    public var today: String { DayStamp.string(for: now(), calendar: calendar) }
}
