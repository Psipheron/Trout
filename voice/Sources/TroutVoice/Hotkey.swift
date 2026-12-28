import Carbon.HIToolbox
import Foundation

// A system-wide hotkey for dictation.
//
// Carbon's RegisterEventHotKey is the only global-hotkey API that works
// without Accessibility permission and fires while another app is frontmost.
// An NSEvent global monitor would need the user to grant Input Monitoring, so
// it is not an option for a helper that should just work.
struct HotkeySpec: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String

    /// Parses specs like "f8", "ctrl+alt+space", or "cmd+shift+d".
    /// Bare function keys are allowed so the default can be a plain F-key;
    /// every other key needs a modifier so a hotkey cannot swallow typing.
    static func parse(_ raw: String) -> HotkeySpec? {
        let parts = raw
            .lowercased()
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, !keyName.isEmpty,
            let key = key(named: keyName)
        else { return nil }

        var modifiers: UInt32 = 0
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command", "meta", "super", "⌘":
                modifiers |= UInt32(cmdKey)
            case "ctrl", "control", "⌃":
                modifiers |= UInt32(controlKey)
            case "opt", "option", "alt", "⌥":
                modifiers |= UInt32(optionKey)
            case "shift", "⇧":
                modifiers |= UInt32(shiftKey)
            default:
                return nil
            }
        }
        let isFunctionKey = keyName.hasPrefix("f") && Int(keyName.dropFirst()) != nil
        guard modifiers != 0 || isFunctionKey else { return nil }

        // Conventional macOS order: control, option, shift, command.
        var label = ""
        if modifiers & UInt32(controlKey) != 0 { label += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { label += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { label += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { label += "⌘" }
        label += key.display

        return HotkeySpec(keyCode: key.code, modifiers: modifiers, label: label)
    }

    private static func key(named name: String) -> (code: UInt32, display: String)? {
        let map: [String: (UInt32, String)] = [
            "space": (49, "Space"),
            "return": (36, "Return"),
            "enter": (36, "Return"),
            "tab": (48, "Tab"),
            "esc": (53, "Esc"),
            "escape": (53, "Esc"),
            "delete": (51, "Delete"),
            "backspace": (51, "Delete"),
            "a": (0, "A"), "s": (1, "S"), "d": (2, "D"), "f": (3, "F"),
            "h": (4, "H"), "g": (5, "G"), "z": (6, "Z"), "x": (7, "X"),
            "c": (8, "C"), "v": (9, "V"), "b": (11, "B"), "q": (12, "Q"),
            "w": (13, "W"), "e": (14, "E"), "r": (15, "R"), "y": (16, "Y"),
            "t": (17, "T"), "1": (18, "1"), "2": (19, "2"), "3": (20, "3"),
            "4": (21, "4"), "6": (22, "6"), "5": (23, "5"), "=": (24, "="),
            "9": (25, "9"), "7": (26, "7"), "-": (27, "-"), "8": (28, "8"),
            "0": (29, "0"), "]": (30, "]"), "o": (31, "O"), "u": (32, "U"),
            "[": (33, "["), "i": (34, "I"), "p": (35, "P"), "l": (37, "L"),
            "j": (38, "J"), "'": (39, "'"), "k": (40, "K"), ";": (41, ";"),
            "\\": (42, "\\"), ",": (43, ","), "/": (44, "/"), "n": (45, "N"),
            "m": (46, "M"), ".": (47, "."), "`": (50, "`"),
            "f1": (122, "F1"), "f2": (120, "F2"), "f3": (99, "F3"),
            "f4": (118, "F4"), "f5": (96, "F5"), "f6": (97, "F6"),
            "f7": (98, "F7"), "f8": (100, "F8"), "f9": (101, "F9"),
            "f10": (109, "F10"), "f11": (103, "F11"), "f12": (111, "F12"),
            "f13": (105, "F13"), "f14": (107, "F14"), "f15": (113, "F15"),
            "f16": (106, "F16"), "f17": (64, "F17"), "f18": (79, "F18"),
            "f19": (80, "F19"), "f20": (90, "F20"),
        ]
        guard let entry = map[name] else { return nil }
        return (entry.0, entry.1)
    }
}

// One global hotkey for the life of the process. The Carbon handler runs on
// the main thread, so the callback may touch AppKit directly.
final class GlobalHotkey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var onPress: (() -> Void)?
    private var onRelease: (() -> Void)?

    private static let signature: OSType = 0x5452_4F54 // 'TROT'

    /// Registers spec, replacing any previous hotkey. Press and release are
    /// both delivered, which is what makes hold-to-talk possible: the key
    /// going down starts capture and the key coming up ends it. Returns false
    /// when another app already owns the combination.
    @discardableResult
    func register(
        _ spec: HotkeySpec,
        onPress: @escaping () -> Void,
        onRelease: (() -> Void)? = nil
    ) -> Bool {
        unregister()
        self.onPress = onPress
        self.onRelease = onRelease

        let eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            ),
        ]
        let installStatus = eventTypes.withUnsafeBufferPointer { buffer in
            InstallEventHandler(
                GetApplicationEventTarget(),
                hotkeyHandler,
                buffer.count,
                buffer.baseAddress,
                Unmanaged.passUnretained(self).toOpaque(),
                &handlerRef
            )
        }
        guard installStatus == noErr else { return false }

        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let registerStatus = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr else {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        onPress = nil
        onRelease = nil
    }

    fileprivate func fire(eventKind: UInt32) {
        switch eventKind {
        case UInt32(kEventHotKeyPressed):
            onPress?()
        case UInt32(kEventHotKeyReleased):
            onRelease?()
        default:
            break
        }
    }

    deinit { unregister() }
}

// A non-capturing C callback: Carbon hands the event to the instance that
// registered the hotkey, and the instance decides what to do.
private let hotkeyHandler: EventHandlerUPP = { _, event, userData in
    guard let userData, let event else { return noErr }
    let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
    hotkey.fire(eventKind: UInt32(GetEventKind(event)))
    return noErr
}
