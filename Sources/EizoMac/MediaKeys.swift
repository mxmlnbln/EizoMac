import AppKit
import ApplicationServices

/// Intercepts the keyboard brightness keys system-wide (needs Accessibility permission).
final class MediaKeyTap {
    private static let nxKeyBrightnessUp = 2
    private static let nxKeyBrightnessDown = 3
    // Some keyboards send brightness as regular key codes instead of media keys.
    private static let upKeyCodes: Set<Int64> = [144, 113]   // brightness up, F15
    private static let downKeyCodes: Set<Int64> = [145, 107] // brightness down, F14

    private var tap: CFMachPort?
    private let handler: (_ up: Bool, _ fine: Bool) -> Void

    init(handler: @escaping (_ up: Bool, _ fine: Bool) -> Void) {
        self.handler = handler
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func promptForAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask: CGEventMask = (1 << 14) /* NSSystemDefined */ | (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon!).takeUnretainedValue()
            return me.handle(type: type, event: event)
        }, userInfo: refcon) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let flags = event.flags
        let fine = flags.contains(.maskAlternate) && flags.contains(.maskShift)

        if type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 {
            let keyCode = (ns.data1 & 0xFFFF0000) >> 16
            let keyDown = ((ns.data1 & 0xFF00) >> 8) == 0xA
            guard keyCode == Self.nxKeyBrightnessUp || keyCode == Self.nxKeyBrightnessDown else {
                return Unmanaged.passUnretained(event)
            }
            if keyDown { fire(up: keyCode == Self.nxKeyBrightnessUp, fine: fine) }
            return nil // swallow: no "not supported" HUD from macOS
        }
        if type == .keyDown {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if Self.upKeyCodes.contains(code) { fire(up: true, fine: fine); return nil }
            if Self.downKeyCodes.contains(code) { fire(up: false, fine: fine); return nil }
        }
        return Unmanaged.passUnretained(event)
    }

    private func fire(up: Bool, fine: Bool) {
        DispatchQueue.main.async { self.handler(up, fine) }
    }
}
