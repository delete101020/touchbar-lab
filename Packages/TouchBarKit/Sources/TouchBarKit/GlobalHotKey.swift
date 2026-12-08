import Carbon.HIToolbox

/// Global hotkey via Carbon `RegisterEventHotKey` (no Accessibility permission needed).
@MainActor
public final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void
    /// Each instance gets its own id: every installed handler sees every hotkey press,
    /// so a handler only acts on (and consumes) its own id.
    private let hotKeyID: UInt32
    private static var nextID: UInt32 = 1
    private static let signature = OSType(0x4353_5442)   // 'CSTB'

    public init(action: @escaping () -> Void) {
        self.action = action
        hotKeyID = Self.nextID
        Self.nextID += 1
    }

    public func register(keyCode: UInt32, modifiers: UInt32) -> OSStatus {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        var status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            return MainActor.assumeIsolated {
                let me = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                guard got == noErr, pressed.signature == GlobalHotKey.signature, pressed.id == me.hotKeyID else {
                    return OSStatus(eventNotHandledErr)
                }
                me.action()
                return noErr
            }
        }, 1, &spec, ctx, &handlerRef)
        guard status == noErr else { return status }
        let id = EventHotKeyID(signature: Self.signature, id: hotKeyID)
        status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        return status
    }

    public func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil; handlerRef = nil
    }
}
