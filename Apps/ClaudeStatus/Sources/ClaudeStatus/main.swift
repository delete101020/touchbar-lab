// ClaudeStatus: background (no Dock icon) app showing Claude Code session state on
// the Touch Bar system-wide, and answering PermissionRequest hooks via Allow/Deny.
//
// Usage: ClaudeStatus [--debug [--debug-pasteboard] [--debug-silent]]
//   --debug             honour `debug-answer` / `debug-bar` / `debug-clip` / `debug-focus`
//                       socket messages (test-only paths). OFF by default.
//   --debug-silent      (requires --debug) focus sounds run the audio engine but write
//                       silence and set the output volume to 0. `debug-focus play` is
//                       refused without it.
//   --debug-pasteboard  (requires --debug) the clipboard segment watches a uniquely named
//                       private NSPasteboard instead of the general one, and never
//                       synthesizes Cmd+V. For tests with fake content.

import AppKit
import ClaudeStatusCore
import ClipboardCore
import FocusCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    var server: SocketServer?
    var touchBar: TouchBarController!
    var menuBar: MenuBarController!
    var pruneTimer: Timer?
    let clipboard: ClipboardController
    var hotKey: GlobalHotKey?
    let focus: FocusController
    var focusHotKey: GlobalHotKey?

    init(debug: Bool, privatePasteboard: Bool, silentAudio: Bool) {
        focus = FocusController(silent: silentAudio)
        model = AppModel(debug: debug)
        let pb = privatePasteboard
            ? NSPasteboard(name: NSPasteboard.Name("dev.touchbarlab.ClaudeStatus.debug.\(UUID().uuidString)"))
            : NSPasteboard.general
        clipboard = ClipboardController(pasteboard: pb, isPrivate: privatePasteboard)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("ClaudeStatus starting (pid \(getpid()), debug=\(model.debug), socket=\(Paths.socketPath))")
        if model.debug { log("WARNING: --debug enabled: debug-answer messages can answer permission requests") }

        touchBar = TouchBarController(model: model)
        touchBar.clipboard = clipboard
        touchBar.focus = focus
        menuBar = MenuBarController(model: model, touchBar: touchBar, clipboard: clipboard, focus: focus)
        focus.onStateChange = { [weak self] in
            self?.touchBar.focusChanged()
            self?.menuBar.refresh()
        }
        focus.onTick = { [weak self] in self?.touchBar.focusTick() }
        model.onTurnFinished = { [weak self] in self?.focus.turnFinished() }
        model.focusSnapshot = { [weak self] in
            guard let self else { return nil }
            return self.focus.snapshot(modeShown: self.touchBar.focusMode)
        }
        model.onDebugFocus = { [weak self] msg, conn in self?.handleDebugFocus(msg, conn) }
        clipboard.onChange = { [weak self] in self?.touchBar.clipboardChanged() }
        model.clipboardSnapshot = { [weak self] in
            guard let self else { return nil }
            return self.clipboard.snapshot(modeShown: self.touchBar.clipboardMode, detailSlot: self.touchBar.clipboardDetailSlot)
        }
        model.onDebugClip = { [weak self] msg, conn in self?.handleDebugClip(msg, conn) }
        model.onChange = { [weak self] in
            guard let self else { return }
            // Claude side of the focus policy: duck while a permission request is pending.
            self.focus.setPermissionPending(!self.model.store.permissions.isEmpty)
            self.touchBar.refresh()
            self.menuBar.refresh()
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
        clipboard.start()
        let hk = GlobalHotKey { [weak self] in self?.touchBar.toggleClipboardMode(via: "hotkey") }
        let st = hk.register(keyCode: ClipboardController.hotKeyCode, modifiers: ClipboardController.hotKeyModifiers)
        if st == noErr {
            hotKey = hk
            log("clipboard: global hotkey \(ClipboardController.hotKeyDescription) registered")
        } else {
            log("clipboard: global hotkey \(ClipboardController.hotKeyDescription) NOT registered (OSStatus \(st); already taken?)")
        }
        focus.start()
        let fhk = GlobalHotKey { [weak self] in self?.focus.toggle(via: "hotkey") }
        let fst = fhk.register(keyCode: FocusController.hotKeyCode, modifiers: FocusController.hotKeyModifiers)
        if fst == noErr {
            focusHotKey = fhk
            log("focus: global hotkey \(FocusController.hotKeyDescription) registered (toggles playback)")
        } else {
            log("focus: global hotkey \(FocusController.hotKeyDescription) NOT registered (OSStatus \(fst); already taken?)")
        }

        pruneTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { model.prune() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        log("ClaudeStatus quitting")
        model.dismissAll()   // waiting hooks get EOF -> no output -> terminal prompt
        server?.stop()
        clipboard.stop()
        focus.shutdown()
        hotKey?.unregister()
        focusHotKey?.unregister()
        touchBar?.uninstall()
    }

    /// --debug only (AppModel gates it). Replies with a status snapshot, then closes.
    private func handleDebugFocus(_ msg: WireMessage, _ conn: Connection) {
        var ok = true
        switch msg.behavior {
        case "show": touchBar.enterFocusMode(via: "debug-focus")
        case "hide": touchBar.exitFocusMode(via: "debug-focus")
        case "play":
            // Never make sound from a test command: only in silent mode.
            if focus.silent { focus.play(via: "debug-focus") } else {
                ok = false
                log("debug-focus play REFUSED: app not launched with --debug-silent")
            }
        case "stop": focus.stop(via: "debug-focus")
        case "sound":
            if let k = msg.text.flatMap(NoiseKind.init(rawValue:)) { focus.setSound(k, via: "debug-focus") } else { ok = false }
        case "volume":
            if let v = msg.text.flatMap(Double.init) { focus.setVolume(v, final: true, via: "debug-focus") } else { ok = false }
        case "timer":
            if msg.text == "off" { focus.setTimer(minutes: nil, via: "debug-focus") }
            else if let m = msg.text.flatMap(Double.init), m > 0 {
                if focus.silent || focus.userPlaying { focus.setTimer(minutes: m, via: "debug-focus") } else {
                    ok = false   // a timer would start playback
                    log("debug-focus timer REFUSED: would start audible playback (no --debug-silent)")
                }
            } else { ok = false }
        case "mic":
            switch msg.text {
            case "on": focus.setMicOverride(true)
            case "off": focus.setMicOverride(false)
            case "real": focus.setMicOverride(nil)
            default: ok = false
            }
        default:
            ok = false
            log("debug-focus: unknown behavior \(msg.behavior ?? "nil")")
        }
        var snap = model.store.snapshot(debug: model.debug)
        snap.focus = focus.snapshot(modeShown: touchBar.focusMode)
        conn.send(WireMessage(kind: .statusReply, id: ok ? "ok" : "error", snapshot: snap))
        conn.close()
    }

    /// --debug only (AppModel gates it). Replies with a status snapshot, then closes.
    private func handleDebugClip(_ msg: WireMessage, _ conn: Connection) {
        var ok = true
        switch msg.behavior {
        case "show": touchBar.enterClipboardMode(via: "debug-clip")
        case "hide": touchBar.exitClipboardMode(via: "debug-clip")
        case "tap", "longpress":
            ok = touchBar.debugClipboardAction(slot: msg.id ?? "r0", longPress: msg.behavior == "longpress")
            if !ok { log("debug-clip: no entry in slot \(msg.id ?? "r0")") }
        case "detail":
            ok = touchBar.debugClipboardDetail(slot: msg.id ?? "r0")
            if !ok { log("debug-clip: no entry with transforms in slot \(msg.id ?? "r0")") }
        case "transform":
            ok = touchBar.debugClipboardTransform(slot: msg.id ?? "r0", transform: msg.text ?? "")
            if !ok { log("debug-clip: transform \(msg.text ?? "?") not applicable to slot \(msg.id ?? "r0")") }
        case "clear": touchBar.debugClearHistory()
        case "write":
            ok = clipboard.debugWrite(text: msg.text, types: msg.types ?? [], imageSize: msg.imageSize)
            if ok { clipboard.poll() }   // capture now rather than up to 0.5 s later
        default:
            ok = false
            log("debug-clip: unknown behavior \(msg.behavior ?? "nil")")
        }
        var snap = model.store.snapshot(debug: model.debug)
        snap.clipboard = clipboard.snapshot(modeShown: touchBar.clipboardMode, detailSlot: touchBar.clipboardDetailSlot)
        conn.send(WireMessage(kind: .statusReply, id: ok ? "ok" : "error", snapshot: snap))
        conn.close()
    }
}

let debug = CommandLine.arguments.contains("--debug")
let wantsPrivatePasteboard = CommandLine.arguments.contains("--debug-pasteboard")
let wantsSilentAudio = CommandLine.arguments.contains("--debug-silent")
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
if wantsPrivatePasteboard && !debug {
    log("--debug-pasteboard ignored: it requires --debug (watching the general pasteboard)")
}
if wantsSilentAudio && !debug {
    log("--debug-silent ignored: it requires --debug")
}
let delegate = AppDelegate(debug: debug, privatePasteboard: wantsPrivatePasteboard && debug,
                           silentAudio: wantsSilentAudio && debug)
app.delegate = delegate
app.run()
