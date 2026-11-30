import AppKit
import ApplicationServices

/// Intercepts the keyboard's volume keys (F10/F11/F12 on Mac keyboards, and
/// media keys on external ones) with a CGEventTap. Requires Accessibility.
///
/// The handler returns `true` to swallow the key (macOS won't change its own
/// volume) or `false` to pass it through.
final class MediaKeyTap {
    enum Key { case volumeUp, volumeDown, mute }

    /// (key, isRepeat, fine) -> swallow?
    /// `fine` is true when Option+Shift is held (small steps, like macOS).
    var handler: ((Key, Bool, Bool) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    // NX_KEYTYPE_* from IOKit/hidsystem/ev_keymap.h
    private static let keySoundUp = 0
    private static let keySoundDown = 1
    private static let keyMute = 7
    private static let nxSysDefined: UInt32 = 14
    private static let auxControlButtons: Int16 = 8

    static func isTrusted(prompt: Bool) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1) << CGEventMask(Self.nxSysDefined)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: refcon
        ) else { return false }

        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = src
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS disables taps that are slow or when input is secure; turn it back on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == Self.nxSysDefined,
              let ns = NSEvent(cgEvent: event),
              ns.subtype.rawValue == Self.auxControlButtons else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = ns.data1
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyFlags = data1 & 0x0000_FFFF
        let isDown = ((keyFlags & 0xFF00) >> 8) == 0x0A
        let isRepeat = (keyFlags & 0x1) == 1

        let key: Key
        switch keyCode {
        case Self.keySoundUp: key = .volumeUp
        case Self.keySoundDown: key = .volumeDown
        case Self.keyMute: key = .mute
        default: return Unmanaged.passUnretained(event)
        }

        // Decide whether to swallow based on the key-down; swallow the matching
        // key-up too so macOS never sees half a key press.
        if isDown {
            let fine = ns.modifierFlags.contains([.option, .shift])
            let swallow = handler?(key, isRepeat, fine) ?? false
            lastDownSwallowed[key] = swallow
            return swallow ? nil : Unmanaged.passUnretained(event)
        } else {
            let swallow = lastDownSwallowed[key] ?? false
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
    }

    private var lastDownSwallowed: [Key: Bool] = [:]
}
