import Foundation
import Testing
@testable import NotesCore

/// A settable clock for rollover tests.
final class FakeNow: @unchecked Sendable {
    var date: Date
    init(_ d: Date) { date = d }
    var clock: DayClock { DayClock(now: { self.date }, calendar: utc) }
}

@Suite struct TodayListTests {
    @Test func addToggleDelete() {
        var l = TodayList(day: "2026-12-09")
        guard case .added(let a) = l.add("write report", max: 3) else { Issue.record("not added"); return }
        l.add("  call\nbank ", max: 3)
        #expect(l.tasks.map(\.text) == ["write report", "call bank"])
        let r1 = l.add("   ", max: 3)
        #expect(r1 == .empty)
        let r2 = l.toggle(a)
        #expect(r2 == true)
        #expect(l.doneCount == 1 && l.total == 2)
        let r3 = l.toggle(a)
        #expect(r3 == false)
        let r4 = l.toggle(UUID())
        #expect(r4 == nil)
        let r5 = l.delete(a)
        #expect(r5?.text == "write report")
        let r6 = l.delete(a)
        #expect(r6 == nil)
        #expect(l.total == 1)
    }

    @Test func respectsMax() {
        var l = TodayList(day: "2026-12-09")
        for i in 0..<3 { l.add("t\(i)", max: 3) }
        #expect(l.isFull(max: 3))
        let r7 = l.add("one more", max: 3)
        #expect(r7 == .full)
        #expect(l.total == 3)
        // A lower max later never deletes existing tasks; it only blocks adding.
        #expect(l.isFull(max: 1))
        #expect(!l.isFull(max: 6))
    }

    @Test func longTaskIsCut() {
        var l = TodayList(day: "2026-12-09")
        l.add(String(repeating: "z", count: 500), max: 3)
        #expect(l.tasks[0].text.count == TodayList.maxTextLength)
    }

    @Test func slots() {
        var l = TodayList(day: "2026-12-09")
        l.add("a", max: 3); l.add("b", max: 3)
        #expect(l.task(slot: "t1")?.text == "b")
        #expect(l.task(slot: "t2") == nil)
        #expect(l.task(slot: "x0") == nil)
        #expect(l.task(slot: "t") == nil)
    }

    @Test func rollover() {
        var l = TodayList(day: "2026-12-09")
        l.add("done one", max: 6); l.add("open one", max: 6); l.add("open two", max: 6)
        l.toggle(l.tasks[0].id)
        #expect(l.rolledOver(to: "2026-12-09", carryOver: true) == l)
        let next = l.rolledOver(to: "2026-12-10", carryOver: true)
        #expect(next.day == "2026-12-10")
        #expect(next.tasks.map(\.text) == ["open one", "open two"])
        #expect(next.tasks.allSatisfy { !$0.done })
        #expect(next.tasks.map(\.id) == Array(l.tasks.dropFirst()).map(\.id))
        let dropped = l.rolledOver(to: "2026-12-10", carryOver: false)
        #expect(dropped.tasks.isEmpty && dropped.day == "2026-12-10")
    }
}

@Suite struct TodayStoreTests {
    @Test func roundTrip() throws {
        var l = TodayList(day: "2026-12-09")
        l.add("a", max: 3); l.add("b", max: 3)
        l.toggle(l.tasks[1].id)
        let data = try TodayStore.encode(l)
        #expect(TodayStore.decode(data) == l)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"version\" : 1"))
        #expect(json.contains("\"day\" : \"2026-12-09\""))
    }

    @Test func rejectsBadFiles() {
        #expect(TodayStore.decode(Data("not json".utf8)) == nil)
        #expect(TodayStore.decode(Data(#"{"version":2,"day":"2026-12-09","tasks":[]}"#.utf8)) == nil)
        #expect(TodayStore.decode(Data(#"{"version":1,"day":"yesterday","tasks":[]}"#.utf8)) == nil)
        #expect(TodayStore.decode(Data(#"{"version":1,"day":"2026-12-09","tasks":[]}"#.utf8)) == TodayList(day: "2026-12-09"))
    }

    @Test func savesOwnerOnly() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = (dir as NSString).appendingPathComponent("sub/today.json")
        let store = TodayStore(path: path)
        #expect(store.load() == .missing)
        var l = TodayList(day: "2026-12-09")
        l.add("x", max: 3)
        try store.save(l)
        #expect(mode(path) == 0o600)
        #expect(mode((path as NSString).deletingLastPathComponent) == 0o700)
        #expect(store.load() == .loaded(l))
        try "garbage".write(toFile: path, atomically: false, encoding: .utf8)
        #expect(store.load() == .unreadable)
        // No temp files left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent) == ["today.json"])
    }
}

@Suite struct TodayBookTests {
    @Test func persistsEveryChange() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let now = FakeNow(noon)
        let store = TodayStore(path: (dir as NSString).appendingPathComponent("today.json"))
        var book = TodayBook(store: store, clock: now.clock)
        #expect(book.list.day == "2026-12-09")
        guard case .added(let id) = book.add("first") else { Issue.record("not added"); return }
        book.add("second")
        book.toggle(id)
        let reloaded = TodayBook(store: store, clock: now.clock)
        #expect(reloaded.list == book.list)
        #expect(reloaded.list.doneCount == 1)
        book.delete(id)
        #expect(TodayBook(store: store, clock: now.clock).list.tasks.map(\.text) == ["second"])
        #expect(book.saveError == nil)
    }

    @Test func rollsOverOnANewDay() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let now = FakeNow(noon)
        let store = TodayStore(path: (dir as NSString).appendingPathComponent("today.json"))
        var book = TodayBook(store: store, clock: now.clock)
        book.add("done"); book.add("carry me")
        book.toggle(book.list.tasks[0].id)
        let sameDay = book.rollOver()
        #expect(!sameDay)

        now.date = noon.addingTimeInterval(86_400)
        // A fresh launch on the next day loads yesterday's list as stored, then rolls over.
        var next = TodayBook(store: store, clock: now.clock)
        #expect(next.list.day == "2026-12-09")
        let r8 = next.rollOver()
        #expect(r8)
        #expect(next.list.day == "2026-12-10")
        #expect(next.list.tasks.map(\.text) == ["carry me"])
        #expect(TodayBook(store: store, clock: now.clock).list.day == "2026-12-10")   // saved

        // Without carry-over, every change after midnight starts from an empty list.
        now.date = noon.addingTimeInterval(2 * 86_400)
        var s = TodaySettings(); s.carryOver = false
        var dropped = TodayBook(store: store, settings: s, clock: now.clock)
        dropped.add("fresh")
        #expect(dropped.list.day == "2026-12-11")
        #expect(dropped.list.tasks.map(\.text) == ["fresh"])
    }

    @Test func addRespectsSettings() {
        var s = TodaySettings(); s.maxTasks = 2
        var book = TodayBook(store: nil, settings: s, clock: FakeNow(noon).clock)
        book.add("a"); book.add("b")
        #expect(book.isFull)
        let r9 = book.add("c")
        #expect(r9 == .full)
        book.settings.maxTasks = 3
        #expect(!book.isFull)
    }

    @Test func unreadableFileStartsEmpty() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = (dir as NSString).appendingPathComponent("today.json")
        try "{broken".write(toFile: path, atomically: false, encoding: .utf8)
        var book = TodayBook(store: TodayStore(path: path), clock: FakeNow(noon).clock)
        #expect(book.loadedUnreadable)
        #expect(book.list.total == 0)
        book.add("new")
        #expect(TodayStore(path: path).load() == .loaded(book.list))
    }

    @Test func saveErrorIsReported() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        // The store's parent "directory" is a regular file: saving must fail, not crash.
        let blocker = (dir as NSString).appendingPathComponent("file")
        try "x".write(toFile: blocker, atomically: false, encoding: .utf8)
        var book = TodayBook(store: TodayStore(path: (blocker as NSString).appendingPathComponent("today.json")),
                             clock: FakeNow(noon).clock)
        book.add("a")
        #expect(book.saveError != nil)
        #expect(book.list.total == 1)   // kept in memory
    }
}
