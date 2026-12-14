import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Register one explicit chord with macOS. No input event tap, polling or Accessibility access.
@MainActor
final class TemporarySessionHotKey {
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var open: (() -> Void)?

    func enable() -> Bool {
        guard registration == nil else { return true }
        let target = GetApplicationEventTarget()
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x50695453, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<TemporarySessionHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { owner.open?() }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return false }
        let id = EventHotKeyID(signature: 0x50695453, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey | cmdKey), id, target, 0, &registration) == noErr else {
            disable()
            return false
        }
        return true
    }

    func disable() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
    }
}

struct TemporarySessionHotKeyHost: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let appState: PiTaskAppState

    func body(content: Content) -> some View {
        content.onAppear {
            let open = openWindow
            let state = appState
            state.sessionHotKey.open = { [weak state] in
                guard let state else { return }
                NSApp.activate()
                open(id: "task-workspace")
                state.createTemporarySession()
            }
            if UserDefaults.standard.bool(forKey: "PiTask.globalSessionShortcut") {
                appState.setSessionHotKey(true)
            }
        }
    }
}
