import Foundation

/// What a segment's factory gets to decide whether (and how) to exist.
struct SegmentEnvironment {
    /// The app runs with `--debug` (debug socket commands are honoured).
    let debug: Bool
    /// The process arguments, for segment-specific flags (`--debug-pasteboard`, …).
    let arguments: [String]

    func flag(_ name: String) -> Bool { arguments.contains(name) }
}

/// The Claude side of the app, as a segment may see it. Read-only: there is deliberately
/// nothing here to answer, dismiss or show a permission request.
struct ClaudeContext {
    /// At least one permission request is waiting (the bar is showing it).
    let permissionPending: Bool
    /// Number of live Claude Code sessions.
    let sessionCount: Int
}

/// Optional: a segment that reacts to Claude Code session state.
@MainActor
protocol ClaudeAware: AnyObject {
    /// After every change of the Claude state, before the bar refreshes.
    func claudeDidChange(_ claude: ClaudeContext)
    /// A session finished its turn (Stop hook event), after the bar refreshed.
    func claudeTurnFinished()
}

extension ClaudeAware {
    func claudeDidChange(_ claude: ClaudeContext) {}
    func claudeTurnFinished() {}
}
