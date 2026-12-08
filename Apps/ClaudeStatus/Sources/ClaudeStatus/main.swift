// ClaudeStatus: background (no Dock icon) app showing Claude Code session state on
// the Touch Bar system-wide, and answering PermissionRequest hooks via Allow/Deny.
//
// Usage: ClaudeStatus [--debug]
//   --debug  honour `debug-answer` socket messages (test-only path to answer a
//            permission request without tapping). OFF by default.

import AppKit
import ClaudeStatusCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    var server: SocketServer?
    var touchBar: TouchBarController!
    var menuBar: MenuBarController!
    var pruneTimer: Timer?

    init(debug: Bool) {
        model = AppModel(debug: debug)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("ClaudeStatus starting (pid \(getpid()), debug=\(model.debug), socket=\(Paths.socketPath))")
        if model.debug { log("WARNING: --debug enabled: debug-answer messages can answer permission requests") }

        touchBar = TouchBarController(model: model)
        menuBar = MenuBarController(model: model, touchBar: touchBar)
        model.onChange = { [weak self] in
            self?.touchBar.refresh()
            self?.menuBar.refresh()
        }
        model.onPermissionQueued = { [weak self] req in self?.touchBar.permissionQueued(req) }
        model.onDebugBar = { [weak self] show in
            guard let tb = self?.touchBar else { return }
            if show { tb.show(auto: false) } else { tb.hide() }
        }
        let model = self.model
        let server = SocketServer(
            path: Paths.socketPath,
            onMessage: { conn, msg in
                DispatchQueue.main.async { MainActor.assumeIsolated { model.handle(msg, from: conn) } }
            },
            onClose: { conn in
                DispatchQueue.main.async { MainActor.assumeIsolated { model.connectionClosed(conn) } }
            })
        do {
            try server.start()
            self.server = server
            log("socket: listening on \(Paths.socketPath)")
        } catch {
            log("FATAL: \(error)")
            exit(1)
        }
        // Only after we own the socket (a refused second instance must not touch the bar).
        touchBar.install()

        pruneTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { model.prune() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        log("ClaudeStatus quitting")
        model.dismissAll()   // waiting hooks get EOF -> no output -> terminal prompt
        server?.stop()
        touchBar?.uninstall()
    }
}

let debug = CommandLine.arguments.contains("--debug")
try? FileManager.default.createDirectory(atPath: Paths.supportDir, withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
log.open(path: Paths.logPath)
signal(SIGPIPE, SIG_IGN)

var signalSources: [DispatchSourceSignal] = []
// Quit cleanly on SIGTERM/SIGINT so the socket is unlinked and waiting hooks see EOF.
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    src.resume()
    signalSources.append(src)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate(debug: debug)
app.delegate = delegate
app.run()
