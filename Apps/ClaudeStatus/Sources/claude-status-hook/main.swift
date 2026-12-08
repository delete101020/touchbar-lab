// claude-status-hook: Claude Code hook command that forwards hook input to the
// ClaudeStatus app over a Unix domain socket.
//
// Contract (never break or slow Claude Code):
//   * Any failure (app not running, bad input, socket error) -> exit 0, no stdout.
//   * Non-permission events are fire-and-forget (connect + write + close).
//   * PermissionRequest: wait for the app's decision. Prints the decision JSON ONLY
//     when the app sends an explicit "allow"/"deny" for this request id. Timeout,
//     dismissal, EOF or anything unexpected -> exit 0 with no output, so Claude Code
//     falls back to its normal permission prompt. Nothing here ever defaults to allow.
//
// Options:  --timeout <seconds>   permission wait (default 30; env CLAUDE_STATUS_TIMEOUT)

import ClaudeStatusCore
import Darwin
import Foundation

func quietExit() -> Never { exit(0) }

signal(SIGPIPE, SIG_IGN)

let env = ProcessInfo.processInfo.environment
var permissionTimeout: Double = Double(env["CLAUDE_STATUS_TIMEOUT"] ?? "") ?? 30
do {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--timeout"), i + 1 < args.count, let t = Double(args[i + 1]) {
        permissionTimeout = t
    }
    permissionTimeout = min(max(permissionTimeout, 1), 3600)
}

// 1. Read hook input (cap at 8 MB; huge tool inputs are possible but rare).
let input = FileHandle.standardInput.readDataToEndOfFile()
guard !input.isEmpty, input.count < 8 << 20,
      let hook = try? JSONDecoder().decode(JSONValue.self, from: input),
      let eventName = hook["hook_event_name"]?.stringValue else { quietExit() }

// 2. Profile: CLAUDE_CONFIG_DIR (inherited from Claude Code) > transcript_path > ~/.claude
let (profile, source) = ProfileDetector.detect(environment: env, transcriptPath: hook["transcript_path"]?.stringValue)
let envConfigDir = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }

// 3. PID of the Claude Code process. Claude Code exports CLAUDE_PID to hooks (verified
//    on 2.1.339); otherwise use the first ancestor that isn't a shell/wrapper.
func claudePid() -> Int32? {
    if let s = env["CLAUDE_STATUS_SESSION_PID"], let p = Int32(s) { return p }  // tests
    if let s = env["CLAUDE_PID"], let p = Int32(s), p > 1 { return p }
    let skip: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "timeout", "nice", "caffeinate"]
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let comm = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        if !skip.contains(comm) { return pid }
        pid = info.kp_eproc.e_ppid
    }
    return nil
}

let isPermission = eventName == "PermissionRequest"
var message = WireMessage(kind: isPermission ? .permission : .event, hook: hook,
                          configDir: profile.configDir, configDirSource: source,
                          envConfigDir: envConfigDir, pid: claudePid())
let requestId = UUID().uuidString
if isPermission { message.id = requestId }

// 4. Connect (fails immediately if the app isn't running).
guard let line = try? message.encodedLine(),
      let fd = try? UnixSocket.connect(path: Paths.socketPath, timeoutMs: 150) else { quietExit() }
UnixSocket.setSendTimeout(fd: fd, ms: 250)
guard UnixSocket.writeAll(fd: fd, data: line) else { close(fd); quietExit() }

guard isPermission else { close(fd); quietExit() }

// 5. Permission: wait for exactly one decision line for our id.
guard let reply = UnixSocket.readLine(fd: fd, timeoutMs: Int(permissionTimeout * 1000)),
      let decisionMsg = try? WireMessage.decode(line: reply),
      decisionMsg.kind == .decision,
      decisionMsg.id == requestId,
      let behavior = decisionMsg.behavior,
      let decision = PermissionDecision(rawValue: behavior) else {
    close(fd)
    quietExit()
}
close(fd)
var out = decision.hookOutput()
out.append(0x0A)
UnixSocket.writeAll(fd: STDOUT_FILENO, data: out)
exit(0)
