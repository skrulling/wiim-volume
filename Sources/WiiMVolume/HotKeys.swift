import AppKit
import Carbon.HIToolbox

/// A key combination, stored as a Carbon virtual key code plus Carbon modifiers.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        modifiers = Self.carbonModifiers(event.modifierFlags)
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    var isFunctionKey: Bool { Self.functionKeys[Int(keyCode)] != nil }

    /// Plain letters or Shift+letter would break normal typing, so require
    /// Control, Option or Command, except for function keys (F1–F20).
    var isValid: Bool {
        let strong = UInt32(controlKey) | UInt32(optionKey) | UInt32(cmdKey)
        return isFunctionKey || modifiers & strong != 0
    }

    /// e.g. "⌃⌥↑" or "⇧⌘F12"
    var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(Int(keyCode))
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let specialKeys: [Int: String] = [
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤",
        kVK_ANSI_KeypadPlus: "Keypad +", kVK_ANSI_KeypadMinus: "Keypad −",
        kVK_ANSI_KeypadMultiply: "Keypad ×", kVK_ANSI_KeypadDivide: "Keypad ÷",
    ]

    private static func keyName(_ code: Int) -> String {
        if let n = functionKeys[code] ?? specialKeys[code] { return n }
        return characterForKey(code)?.uppercased() ?? "Key \(code)"
    }

    /// The character the key produces on the current keyboard layout.
    private static func characterForKey(_ code: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }
}

/// System-wide keyboard shortcuts via Carbon's RegisterEventHotKey.
/// These work in every app and, unlike the volume-key tap, need no
/// Accessibility permission.
final class HotKeyCenter {
    enum Action: UInt32, CaseIterable {
        case volumeUp = 1, volumeDown = 2, mute = 3

        var title: String {
            switch self {
            case .volumeUp: return "Volume Up"
            case .volumeDown: return "Volume Down"
            case .mute: return "Mute"
            }
        }

        var defaultsKey: String { "shortcut.\(rawValue)" }
    }

    var onPress: ((Action) -> Void)?
    var onRelease: ((Action) -> Void)?

    private var refs: [Action: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private static let signature: OSType = 0x5769_694D   // 'WiiM'

    init() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard err == noErr, id.signature == HotKeyCenter.signature,
                  let action = Action(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
            let me = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) {
                me.onPress?(action)
            } else {
                me.onRelease?(action)
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    // MARK: - Saved shortcuts

    func saved(_ action: Action) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: action.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Shortcut.self, from: data)
    }

    /// Saves and registers a shortcut. Returns false if another app already
    /// owns that combination (nothing is saved then).
    @discardableResult
    func set(_ shortcut: Shortcut?, for action: Action) -> Bool {
        unregister(action)
        guard let shortcut else {
            UserDefaults.standard.removeObject(forKey: action.defaultsKey)
            return true
        }
        guard register(shortcut, for: action) else {
            if let old = saved(action) { register(old, for: action) }
            return false
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(shortcut), forKey: action.defaultsKey)
        return true
    }

    func registerAllSaved() {
        for a in Action.allCases {
            unregister(a)
            if let s = saved(a) { register(s, for: a) }
        }
    }

    /// Temporarily drop all shortcuts (while recording a new one).
    func unregisterAll() {
        for a in Action.allCases { unregister(a) }
    }

    @discardableResult
    private func register(_ s: Shortcut, for action: Action) -> Bool {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(s.keyCode, s.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[action] = ref
        return true
    }

    private func unregister(_ action: Action) {
        if let ref = refs.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
    }
}
