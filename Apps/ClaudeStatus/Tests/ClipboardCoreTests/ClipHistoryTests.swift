import BarConfig
import Foundation
import Testing
@testable import ClipboardCore

private func t(_ s: String) -> ClipContent { .text(s, kind: ClipClassifier.classify(s)) }
private func img(_ byte: UInt8, size: Int = 10) -> ClipContent {
    .image(ClipImage(data: Data(repeating: byte, count: size), type: "public.png", pixelWidth: 4, pixelHeight: 3))
}

@Suite struct ClipHistoryTests {
    @Test func newestFirstAndDedupMovesToFront() {
        var h = ClipHistory()
        #expect(h.record(t("a")) == .added)
        #expect(h.record(t("b")) == .added)
        #expect(h.record(t("c")) == .added)
        let idOfA = h.recent[2].id
        #expect(h.record(t("a")) == .movedToFront)
        #expect(h.recent.map(\.content.text) == ["a", "c", "b"])
        #expect(h.recent[0].id == idOfA)   // same entry, not a new one
        #expect(h.recent.count == 3)
    }

    @Test func capacityEvictsOldest() {
        var h = ClipHistory(capacity: 25)
        for i in 0..<30 { h.record(t("item \(i)")) }
        #expect(h.recent.count == 25)
        #expect(h.recent.first?.content.text == "item 29")
        #expect(h.recent.last?.content.text == "item 5")
    }

    @Test func imageCapEvictsOldestImagesOnly() {
        var h = ClipHistory(capacity: 25, maxImages: 2)
        h.record(img(1)); h.record(t("x")); h.record(img(2)); h.record(img(3))
        #expect(h.recent.count == 3)
        #expect(h.recent.map(\.content.kind.name) == ["image", "image", "text"])
        #expect(h.record(img(2)) == .movedToFront)   // de-dup by bytes
    }

    @Test func pinsAreSeparateNotEvictedAndTextOnly() {
        var h = ClipHistory(capacity: 3)
        h.record(t("keep me")); h.record(img(9))
        let keep = h.recent[1].id, image = h.recent[0].id
        #expect(h.togglePin(id: image) == .notPinnable)
        #expect(h.togglePin(id: keep) == .pinned)
        #expect(h.pins.map(\.content.text) == ["keep me"])
        #expect(!h.recent.contains { $0.id == keep })
        for i in 0..<10 { h.record(t("n\(i)")) }
        #expect(h.pins.count == 1)                       // not evicted
        #expect(h.record(t("keep me")) == .matchesPin)   // not duplicated into recent
        #expect(h.recent.count == 3)
        // unpin: back to the front of recent
        #expect(h.togglePin(id: keep) == .unpinned)
        #expect(h.pins.isEmpty)
        #expect(h.recent.first?.content.text == "keep me")
        #expect(h.togglePin(id: UUID()) == .notFound)
    }

    @Test func pinLimit() {
        var h = ClipHistory(maxPins: 1)
        h.record(t("a")); h.record(t("b"))
        #expect(h.togglePin(id: h.recent[0].id) == .pinned)
        #expect(h.togglePin(id: h.recent[0].id) == .pinLimit)
    }

    @Test func clearKeepsPins() {
        var h = ClipHistory()
        h.record(t("p")); h.record(t("r"))
        _ = h.togglePin(id: h.recent[1].id)
        h.clearHistory()
        #expect(h.recent.isEmpty)
        #expect(h.pinnedTexts == ["p"])
    }

    @Test func slots() {
        var h = ClipHistory()
        h.record(t("pin")); h.record(t("one")); h.record(t("two"))
        _ = h.togglePin(id: h.recent[2].id)
        #expect(h.entry(slot: "r0")?.content.text == "two")
        #expect(h.entry(slot: "p0")?.content.text == "pin")
        #expect(h.entry(slot: "r9") == nil)
        #expect(h.entry(slot: "x0") == nil)
        #expect(h.entry(slot: "r-1") == nil)
        #expect(h.slot(matching: t("one")) == "r1")
        #expect(h.slot(matching: t("pin")) == "p0")
        #expect(h.slot(matching: t("nope")) == nil)
    }

    @Test func setPinsRemovesDuplicatesFromRecent() {
        var h = ClipHistory()
        h.record(t("dup")); h.record(t("other"))
        h.setPins(["dup", "fresh"])
        #expect(h.recent.map(\.content.text) == ["other"])
        #expect(h.pinnedTexts == ["dup", "fresh"])
    }

    @Test func pinStoreRoundTripAndPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PinStore(path: dir.appendingPathComponent("pins.json").path)
        #expect(store.load() == [])
        try store.save(["one", "two\nlines", "ünïcødé"])
        #expect(store.load() == ["one", "two\nlines", "ünïcødé"])
        let attrs = try FileManager.default.attributesOfItem(atPath: store.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try store.save([])
        #expect(store.load() == [])
        // Corrupt file -> empty, no crash.
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: store.path))
        #expect(store.load() == [])
    }
}

@Suite struct ClipboardSettingsTests {
    @Test func defaults() {
        let d = ConfigDocument.empty()
        let s = ClipboardSettings.read(d.root)
        #expect(s == ClipboardSettings())
        #expect(s.hotKey?.description == "⌃⌥⌘V")
        #expect(s.historySize == 25 && s.pollInterval == 0.5)
    }

    @Test func clampedAndHotKeyOff() {
        let d = ConfigDocument.parse(#"{"hotkey": "none", "historySize": 0, "pollIntervalSeconds": 0.01}"#)
        let s = ClipboardSettings.read(d.root)
        #expect(s.hotKey == nil)
        #expect(s.historySize == 1 && s.pollInterval == 0.1)
        #expect(d.issues.count == 2)
    }

    @Test func shrinkingTheHistoryDropsTheOldest() {
        var h = ClipHistory(capacity: 5)
        for i in 0..<5 { h.record(.text("t\(i)", kind: .text)) }
        h.setCapacity(2)
        #expect(h.recent.count == 2)
        #expect(h.capacity == 2)
        h.setCapacity(0)
        #expect(h.capacity == 1)
    }
}
