import Carbon
import Foundation

/// A small Carbon-backed global hot key.
///
/// `RegisterEventHotKey` works while FloatReader is in the background and does
/// not require Accessibility permission. The default shortcut is ⌥⌘R.
final class GlobalHotKey {
    private static let signature: OSType = 0x4652_4B59 // "FRKY"
    private static let identifier: UInt32 = 1

    private let action: () -> Void
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    var isRegistered: Bool { hotKeyRef != nil }

    init(action: @escaping () -> Void) {
        self.action = action
        register()
    }

    deinit {
        unregister()
    }

    private func register() {
        guard hotKeyRef == nil, eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<GlobalHotKey>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                owner.performAction()
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )

        guard installStatus == noErr else {
            NSLog("FloatReader: unable to install the global hot-key handler (%d)", installStatus)
            eventHandlerRef = nil
            return
        }

        let hotKeyID = EventHotKeyID(
            signature: Self.signature,
            id: Self.identifier
        )
        let modifiers = UInt32(cmdKey | optionKey)
        let registrationStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_R),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard registrationStatus == noErr else {
            NSLog("FloatReader: unable to register ⌥⌘R (%d)", registrationStatus)
            hotKeyRef = nil
            if let eventHandlerRef {
                RemoveEventHandler(eventHandlerRef)
                self.eventHandlerRef = nil
            }
            return
        }
    }

    private func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func performAction() {
        if Thread.isMainThread {
            action()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.action()
            }
        }
    }
}
