import TouchBarKit

/// The bar's segments, in launcher order (left to right on the home bar).
///
/// Adding a segment = its own folder under Segments/ plus ONE line here.
/// A factory returns nil to stay out (e.g. a debug-only segment in a normal run).
@MainActor
enum SegmentRegistry {
    static func make(_ env: SegmentEnvironment) -> [BarSegment] {
        let all: [BarSegment?] = [
            ClipboardSegment.make(env),
            FocusSegment.make(env),
            WindowsSegment.make(env),
            NotesSegment.make(env),
            TodaySegment.make(env),
            BreaksSegment.make(env),
            ExampleSegment.make(env),
        ]
        return all.compactMap { $0 }
    }
}
