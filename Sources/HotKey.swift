import Carbon.HIToolbox

/// Control-Option-Command-E, from any app. Needs no special permission.
@MainActor
final class HotKey {
    private let action: () -> Void
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Nil if macOS won't give this app the shortcut.
    init?(action: @escaping () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(controlKey | optionKey | cmdKey),
                                         EventHotKeyID(signature: 0x4244_5256, id: 1), GetApplicationEventTarget(), 0, &key)
        if status != noErr {
            stop()
            return nil
        }
    }

    /// Call before letting go of the shortcut.
    func stop() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
    }
}
