import AppKit

/// Intercepts the keyboard's play/pause, next and previous keys (needs Accessibility access).
/// Headphone buttons go straight to MediaRemote and never reach this tap.
final class MediaKeyTap {
    var shouldHandle: (() -> Bool)?
    var onKey: ((Engine.MediaKey) -> Void)?
    var onOption: ((Bool) -> Void)?

    private var tap: CFMachPort?
    var isActive: Bool { tap != nil }

    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        guard AXIsProcessTrusted() else { return false }
        let systemDefined: CGEventMask = 1 << 14  // NSEventTypeSystemDefined
        let mask = systemDefined | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon!).takeUnretainedValue()
            return me.handle(type: type, event: event)
        }
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        tap = t
        let source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        Log.write("media keys: intercepting")
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        case .flagsChanged:
            onOption?(event.flags.contains(.maskAlternate))
            return pass
        default:
            break
        }
        guard type.rawValue == 14, shouldHandle?() == true,
            let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8  // NX_SUBTYPE_AUX_CONTROL_BUTTONS
        else { return pass }

        let data = ns.data1
        let code = (data & 0xFFFF_0000) >> 16
        let flags = data & 0xFFFF
        let isDown = (flags & 0xFF00) >> 8 == 0xA
        let isRepeat = flags & 0x1 == 1

        let key: Engine.MediaKey
        switch code {
        case 16: key = .playPause  // NX_KEYTYPE_PLAY
        case 17, 19: key = .next  // NX_KEYTYPE_NEXT, NX_KEYTYPE_FAST
        case 18, 20: key = .previous  // NX_KEYTYPE_PREVIOUS, NX_KEYTYPE_REWIND
        default: return pass
        }
        if isDown && !isRepeat {
            // Act outside the tap callback so a slow AppleScript can't stall input.
            DispatchQueue.main.async { [weak self] in self?.onKey?(key) }
        }
        return nil  // swallow both key down and key up
    }
}
