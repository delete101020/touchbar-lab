import Foundation

/// The stdout JSON a PermissionRequest hook prints to answer the prompt.
/// Shape per https://code.claude.com/docs/en/hooks#permissionrequest-decision-control
public enum PermissionDecision: String, Sendable {
    case allow
    case deny

    public static let denyMessage = "Denied by the user from the Touch Bar (ClaudeStatus)."

    public func hookOutput() -> Data {
        var decision: [String: Any] = ["behavior": rawValue]
        if self == .deny { decision["message"] = PermissionDecision.denyMessage }
        let obj: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": decision,
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }
}
