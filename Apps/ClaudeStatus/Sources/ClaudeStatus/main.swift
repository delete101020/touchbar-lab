// ClaudeStatus: background (no Dock icon) app showing Claude Code session state on
// the Touch Bar system-wide, and answering PermissionRequest hooks via Allow/Deny.
//
// Usage: ClaudeStatus [--debug [--debug-pasteboard] [--debug-silent] [--debug-example]]
//   --debug             honour `debug-answer` / `debug-bar` / `debug-segment` socket
//                       messages (test-only paths). OFF by default.
//   --debug-silent      (requires --debug) focus sounds run the audio engine but write
//                       silence and set the output volume to 0. `focus play` is
//                       refused without it.
//   --debug-pasteboard  (requires --debug) the clipboard segment watches a uniquely named
//                       private NSPasteboard instead of the general one, and never
//                       synthesizes Cmd+V. For tests with fake content.
//   --debug-example     (requires --debug) adds the example segment (docs/adding-a-segment.md).
//
// The bar is a TouchBarKit `BarHost`: the sessions segment is home, the permission request
// pre-empts everything (PermissionPresenter, not a segment), and the other segments come
// from Segments/SegmentRegistry.swift.
//
// Config: ~/Library/Application Support/ClaudeStatus/config.json (config-debug.json under
// --debug), see docs/daily-use.md. Created with the defaults on first run.

import AppKit
import BarConfig
import ClaudeStatusCore
import TouchBarKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let stripIdentifier = NSTouchBarItem.Identifier("dev.touchbarlab.ClaudeStatus.strip")
    static let mainIdentifier = NSTouchBarItem.Identifier("dev.touchbarlab.ClaudeStatus.main")

    let model: AppModel
    let segments: [BarSegment]
    var server: SocketServer?
    var host: BarHost!
    var permission: PermissionPresenter!
    var menuBar: MenuBarController!
    var config: ConfigManager!
    var settings = AppSettings()
    var pruneTimer: Timer?

    init(debug: Bool, segments: [BarSegment]) {
        model = AppModel(debug: debug)
        self.segments = segments
        super.init()
    }

    private var claudeAware: [ClaudeAware] { segments.compactMap { $0 as? ClaudeAware } }

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("ClaudeStatus starting (pid \(getpid()), debug=\(model.debug), socket=\(Paths.socketPath))")
        if model.debug { log("WARNING: --debug enabled: debug-answer messages can answer permission requests") }

        let model = self.model
        host = BarHost(stripIdentifier: Self.stripIdentifier, mainIdentifier: Self.mainIdentifier,
                       strip: ControlStripItem(identifier: Self.stripIdentifier, title: "○"),
                       home: SessionsSegment(model: model),
                       reservedIds: StatusSnapshot.reservedKeys,
                       log: { log($0) })
        permission = PermissionPresenter(model: model)
        host.preemptor = permission
        for seg in segments { host.register(seg) }
        config = ConfigManager(path: Paths.configPath(debug: model.debug))
        config.apply = { [weak self] doc in self?.applyConfig(doc) }
        config.onReload = { [weak self] in self?.menuBar?.refresh() }
        menuBar = MenuBarController(model: model, host: host, config: config)

        model.onTurnFinished = { [weak self] in self?.claudeAware.forEach { $0.claudeTurnFinished() } }
        model.addSegmentSnapshots = { [weak self] snap in
            guard let self else { return }
            for (id, value) in self.host.snapshots() { snap.setSegment(id, value) }
            snap.setup = SystemFacts.setupReport(config: self.config)
        }
        model.onDebugSegment = { [weak self] msg, conn in self?.handleDebugSegment(msg, conn) }
        model.onChange = { [weak self] in
            guard let self else { return }
            // Claude side of the segments (e.g. focus ducks while a permission request is pending).
            let claude = ClaudeContext(permissionPending: !self.model.store.permissions.isEmpty,
                                       sessionCount: self.model.store.sessions.count)
            self.claudeAware.forEach { $0.claudeDidChange(claude) }
            self.host.refresh()
            self.menuBar.refresh()
        }
        model.onPermissionQueued = { [weak self] _ in self?.host.preemptionArrived() }
        model.onDebugBar = { [weak self] show in
            guard let host = self?.host else { return }
            if show { host.show(auto: false) } else { host.hide() }
        }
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
        host.install()
        // Config before the segments start, so a disabled one never starts.
        config.start()
        host.startSegments()
        log("setup: signing=\(SystemFacts.signing.kind.rawValue)\(SystemFacts.signing.authority.map { " (\($0))" } ?? "") bundle=\(SystemFacts.isBundle) accessibility=\(SystemFacts.accessibilityTrusted)")
    }

    /// Applies a (re)loaded config: the app's own settings, then each segment's slice via the host.
    private func applyConfig(_ doc: ConfigDocument) {
        let s = AppSettings.read(doc.root)
        permission.armDelay = s.armDelay
        if s.armDelay != settings.armDelay { log("permission: arm delay \(s.armDelay) s") }
        model.applySessionExpiry(idle: s.idleExpiry, hard: s.hardExpiry)
        if pruneTimer == nil || s.pruneInterval != settings.pruneInterval {
            pruneTimer?.invalidate()
            let model = self.model
            pruneTimer = Timer.scheduledTimer(withTimeInterval: s.pruneInterval, repeats: true) { _ in
                MainActor.assumeIsolated { model.prune() }
            }
        }
        settings = s
        host.applyConfig(doc.root.section("segments"))
    }

    func applicationWillTerminate(_ notification: Notification) {
        log("ClaudeStatus quitting")
        config?.stop()
        model.dismissAll()   // waiting hooks get EOF -> no output -> terminal prompt
        server?.stop()
        host?.stopSegments()
        host?.uninstall()
    }

    /// --debug only (AppModel gates it). Routes to the segment by id, replies with a status
    /// snapshot (id "ok" | "error"), then closes. Nothing a segment does here can reach the
    /// permission request: the host keeps it in front.
    private func handleDebugSegment(_ msg: WireMessage, _ conn: Connection) {
        let command = SegmentCommand(name: msg.behavior ?? "", target: msg.id, text: msg.text, args: msg.args ?? [:])
        let result = host.routeDebug(segment: msg.segment ?? "", command)
        let ok: Bool
        if case .success = result { ok = true } else { ok = false }
        conn.send(WireMessage(kind: .statusReply, id: ok ? "ok" : "error", snapshot: model.statusSnapshot()))
        conn.close()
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
// Segment factories may log (e.g. an ignored debug flag), so after log.open.
let delegate = AppDelegate(debug: debug,
                           segments: SegmentRegistry.make(SegmentEnvironment(debug: debug, arguments: CommandLine.arguments)))
app.delegate = delegate
app.run()
