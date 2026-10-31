import AppKit
import Carbon.HIToolbox

/// One system-wide hotkey through Carbon's RegisterEventHotKey. It needs no Accessibility
/// permission and sees only this exact key combination, never other typing.
@MainActor
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32

    /// Control+Option+Space by default.
    init(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(controlKey | optionKey), action: @escaping () -> Void) {
        self.action = action
        id = Self.nextID
        Self.nextID += 1
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let key = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.actions[key]?() } }
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else { return }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D45_504C), id: id) // "MEPL"
        if RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr {
            Self.actions[id] = action
        }
    }

    var isRegistered: Bool { ref != nil }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        ref = nil; handler = nil
        Self.actions[id] = nil
    }
}
