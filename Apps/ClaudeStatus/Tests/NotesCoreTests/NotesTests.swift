import BarConfig
import Foundation
import Testing
@testable import NotesCore

/// A fixed calendar (UTC, Gregorian) so the tests do not depend on the machine's zone.
let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

/// 2026-12-09 14:05:00 UTC.
let noon = Date(timeIntervalSince1970: 1_796_825_100)

/// A fresh directory under the system temp dir (never the home directory).
func tempDir() throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NotesCoreTests-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

func mode(_ path: String) -> Int {
    var st = stat()
    _ = lstat(path, &st)
    return Int(st.st_mode & 0o777)
}

@Suite struct NoteFormatTests {
    @Test func dayAndTime() {
        #expect(DayStamp.string(for: noon, calendar: utc) == "2026-12-09")
        #expect(DayStamp.time(for: noon, calendar: utc) == "14:05")
        #expect(NoteFormat.fileName(for: noon, calendar: utc) == "2026-12-09.md")
        var plus7 = utc
        plus7.timeZone = TimeZone(secondsFromGMT: 7 * 3600)!
        // 14:05 UTC is 21:05 at +7, same day; 20:00 UTC is the next day at +7.
        #expect(DayStamp.time(for: noon, calendar: plus7) == "21:05")
        #expect(DayStamp.string(for: noon.addingTimeInterval(6 * 3600), calendar: plus7) == "2026-12-10")
    }

    @Test func dayStampValidation() {
        #expect(DayStamp.isValid("2026-12-09"))
        #expect(!DayStamp.isValid("2026-1-09"))
        #expect(!DayStamp.isValid("2026-12-0x"))
        #expect(!DayStamp.isValid(""))
        #expect(!DayStamp.isValid("../../etc"))
    }

    @Test func lineFormatting() {
        #expect(NoteFormat.line("buy milk", at: noon, calendar: utc) == "- 14:05 buy milk\n")
        #expect(NoteFormat.line("  two\nlines\r\nand\ttab  ", at: noon, calendar: utc) == "- 14:05 two lines and tab\n")
        #expect(NoteFormat.line("   \n\t", at: noon, calendar: utc) == nil)
        #expect(NoteFormat.line("", at: noon, calendar: utc) == nil)
        #expect(NoteFormat.singleLine("a\u{1B}[31mb") == "a[31mb")   // control characters dropped
    }

    @Test func longInputIsCut() {
        let s = NoteFormat.singleLine(String(repeating: "x", count: 5000))!
        #expect(s.count == NoteFormat.maxLength)
        #expect(s.hasSuffix("…"))
        #expect(NoteFormat.singleLine("abcdef", maxLength: 4) == "abc…")
        #expect(NoteFormat.singleLine("abcd", maxLength: 4) == "abcd")
    }

    @Test func parsesRecentNewestFirst() {
        let content = """
        # 2026-12-09

        - 09:00 first
        some prose the user typed by hand
        - 9:00 not a note line
        - 10:30 second
        -  11:00 malformed
        - 12:15 third with - dash
        - 13:00
        """
        let notes = NoteFormat.recent(in: content, limit: 10)
        #expect(notes.map(\.text) == ["third with - dash", "second", "first"])
        #expect(notes.first?.time == "12:15")
        #expect(NoteFormat.recent(in: content, limit: 2).map(\.text) == ["third with - dash", "second"])
        #expect(NoteFormat.recent(in: content, limit: 0).isEmpty)
        #expect(NoteFormat.recent(in: "", limit: 5).isEmpty)
    }

    @Test func formatRoundTrips() {
        let line = NoteFormat.line("hello  world", at: noon, calendar: utc)!
        #expect(NoteFormat.parse(line.dropLast()) == Note(time: "14:05", text: "hello world"))
    }
}

@Suite struct NoteFileTests {
    @Test func createsDirectoryAndFileWithHeader() throws {
        let base = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = (base as NSString).appendingPathComponent("nested/notes")
        let f = NoteFile(directory: dir)
        let r = try f.append("first", at: noon, calendar: utc)
        #expect(r.created)
        #expect(r.length == 5)
        #expect(r.path == (dir as NSString).appendingPathComponent("2026-12-09.md"))
        #expect(try String(contentsOfFile: r.path, encoding: .utf8) == "# 2026-12-09\n\n- 14:05 first\n")
        #expect(mode(r.path) == 0o600)
        #expect(mode(dir) == 0o700)
    }

    @Test func appendsWithoutRewriting() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = NoteFile(directory: dir)
        let path = f.path(for: noon, calendar: utc)
        // A file the user edited by hand, without a trailing newline.
        try "my own heading\n- 08:00 by hand".write(toFile: path, atomically: false, encoding: .utf8)
        let r = try f.append("second", at: noon, calendar: utc)
        #expect(!r.created)
        try f.append("third", at: noon.addingTimeInterval(60), calendar: utc)
        #expect(try String(contentsOfFile: path, encoding: .utf8)
                == "my own heading\n- 08:00 by hand\n- 14:05 second\n- 14:06 third\n")
        #expect(f.recent(on: noon, calendar: utc, limit: 2).map(\.text) == ["third", "second"])
        #expect(f.count(on: noon, calendar: utc) == 3)
    }

    @Test func emptyNoteWritesNothing() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = NoteFile(directory: dir)
        #expect(throws: NotesError.empty) { try f.append(" \n ", at: noon, calendar: utc) }
        #expect(!f.exists(on: noon, calendar: utc))
        #expect(f.recent(on: noon, calendar: utc, limit: 5).isEmpty)
    }

    @Test func refusesSymlink() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = NoteFile(directory: dir)
        let target = (dir as NSString).appendingPathComponent("elsewhere.txt")
        try "keep me\n".write(toFile: target, atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: f.path(for: noon, calendar: utc), withDestinationPath: target)
        #expect(throws: (any Error).self) { try f.append("x", at: noon, calendar: utc) }
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "keep me\n")
        #expect(!f.exists(on: noon, calendar: utc))
    }

    @Test func separateFilePerDay() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = NoteFile(directory: dir)
        try f.append("today", at: noon, calendar: utc)
        try f.append("tomorrow", at: noon.addingTimeInterval(86_400), calendar: utc)
        #expect(f.recent(on: noon, calendar: utc, limit: 5).map(\.text) == ["today"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir).sorted() == ["2026-12-09.md", "2026-12-10.md"])
    }

    @Test func readsOnlyTheTailOfHugeFiles() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = NoteFile(directory: dir)
        let filler = String(repeating: "- 01:00 " + String(repeating: "y", count: 90) + "\n", count: 4000)   // ~400 KB
        try filler.write(toFile: f.path(for: noon, calendar: utc), atomically: false, encoding: .utf8)
        try f.append("last", at: noon, calendar: utc)
        let recent = f.recent(on: noon, calendar: utc, limit: 3)
        #expect(recent.first?.text == "last")
        #expect(recent.count == 3)
    }
}

@Suite struct NotesSettingsTests {
    let home = "/Users/test"

    @Test func defaults() {
        let doc = ConfigDocument.empty()
        let s = NotesSettings.read(doc.root, home: home)
        #expect(s.directory == "/Users/test/Documents/TouchBarNotes")
        #expect(s.hotKey?.configString == NotesSettings.defaultHotKey.configString)
        #expect(s.recentCount == 8)
        #expect(doc.issues.isEmpty)
    }

    @Test func tildeAndClamping() {
        let doc = ConfigDocument.parse(#"{"directory": "~/Notes/daily/", "recentCount": 99, "hotkey": "none"}"#)
        let s = NotesSettings.read(doc.root, home: home)
        #expect(s.directory == "/Users/test/Notes/daily")
        #expect(s.recentCount == 30)
        #expect(s.hotKey == nil)
        #expect(doc.issues.count == 1)
        #expect(NotesSettings.read(ConfigDocument.parse(#"{"recentCount": 0}"#).root, home: home).recentCount == 1)
        #expect(NotesSettings.expandTilde("~", home: home) == home)
        #expect(NotesSettings.expandTilde("/abs", home: home) == "/abs")
        #expect(NotesSettings.expandTilde("~other/x", home: home) == "~other/x")
    }

    @Test func relativeOrEmptyDirectoryFallsBack() {
        for raw in [#""relative/dir""#, #""   ""#, "42"] {
            let doc = ConfigDocument.parse(#"{"directory": \#(raw)}"#)
            #expect(NotesSettings.read(doc.root, home: home).directory == "/Users/test/Documents/TouchBarNotes")
            #expect(doc.issues.count == 1)
        }
    }

    @Test func todaySettings() {
        let d = TodaySettings.read(ConfigDocument.empty().root)
        #expect(d.maxTasks == 3)
        #expect(d.carryOver)
        #expect(d.hotKey == nil)
        let doc = ConfigDocument.parse(#"{"maxTasks": 10, "carryOver": false, "hotkey": "ctrl+alt+cmd+T"}"#)
        let s = TodaySettings.read(doc.root)
        #expect(s.maxTasks == 6)
        #expect(!s.carryOver)
        #expect(s.hotKey?.configString == "ctrl+alt+cmd+T")
        #expect(TodaySettings.read(ConfigDocument.parse(#"{"maxTasks": -2}"#).root).maxTasks == 1)
    }

    @Test func defaultsFileListsEveryKey() {
        let doc = ConfigDocument.empty()
        _ = NotesSettings.read(doc.root.section("segments").section("notes"), home: home)
        _ = TodaySettings.read(doc.root.section("segments").section("today"))
        let json = String(decoding: doc.effectiveJSON(), as: UTF8.self)
        for key in ["directory", "recentCount", "maxTasks", "carryOver"] { #expect(json.contains("\"\(key)\"")) }
        #expect(json.contains("~/Documents/TouchBarNotes"))
    }
}
