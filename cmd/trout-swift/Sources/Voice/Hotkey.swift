import AppKit
import Carbon.HIToolbox
import Foundation

/// Hold-to-talk shortcut spec (e.g. "f8" or "cmd+shift+d"), parsed identically
/// to trout-voice so an existing config keeps working.
struct HotkeySpec: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String

    static func parse(_ raw: String) -> HotkeySpec? {
        let parts = raw.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, !keyName.isEmpty, let key = key(named: keyName) else { return nil }
        var modifiers: UInt32 = 0
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command", "meta", "super", "⌘": modifiers |= UInt32(cmdKey)
            case "ctrl", "control", "⌃": modifiers |= UInt32(controlKey)
            case "opt", "option", "alt", "⌥": modifiers |= UInt32(optionKey)
            case "shift", "⇧": modifiers |= UInt32(shiftKey)
            default: return nil
            }
        }
        let isFunctionKey = keyName.hasPrefix("f") && Int(keyName.dropFirst()) != nil
        guard modifiers != 0 || isFunctionKey else { return nil }
        var label = ""
        if modifiers & UInt32(controlKey) != 0 { label += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { label += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { label += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { label += "⌘" }
        label += key.display
        return HotkeySpec(keyCode: key.code, modifiers: modifiers, label: label)
    }

    private static let keyCodeNames: [UInt32: String] = {
        var out: [UInt32: String] = [:]
        let letters = ["a","s","d","f","h","g","z","x","c","v","b","q","w","e","r","y","t",
                       "1","2","3","4","6","5","=","9","7","-","8","0","]","o","u","[","i","p",
                       "l","j","'","k",";","\\",",","/","n","m",".","`"]
        for name in letters {
            if let e = key(named: name) { out[e.code] = name }
        }
        let specials: [(UInt32, String)] = [
            (49, "space"), (36, "return"), (48, "tab"), (53, "esc"), (51, "delete"),
            (122, "f1"), (120, "f2"), (99, "f3"), (118, "f4"), (96, "f5"), (97, "f6"),
            (98, "f7"), (100, "f8"), (101, "f9"), (109, "f10"), (103, "f11"), (111, "f12"),
            (105, "f13"), (107, "f14"), (113, "f15"), (106, "f16"), (64, "f17"), (79, "f18"),
            (80, "f19"), (90, "f20"),
        ]
        for (code, name) in specials { out[code] = name }
        return out
    }()

    /// Formats a keyDown event as a config string ("cmd+shift+d", "f8", ...).
    /// Returns nil for combinations HotkeySpec.parse would reject.
    static func configString(for event: NSEvent) -> String? {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        var parts: [String] = []
        if mods.contains(.control) { parts.append("ctrl") }
        if mods.contains(.option) { parts.append("opt") }
        if mods.contains(.shift) { parts.append("shift") }
        if mods.contains(.command) { parts.append("cmd") }
        let code = UInt32(event.keyCode)
        var keyName: String?
        if let known = keyCodeNames[code] {
            keyName = known
        } else if let chars = event.charactersIgnoringModifiers?.lowercased(), chars.count == 1 {
            keyName = chars
        }
        guard let name = keyName else { return nil }
        let spec = (parts + [name]).joined(separator: "+")
        return HotkeySpec.parse(spec) != nil ? spec : nil
    }

    private static func key(named name: String) -> (code: UInt32, display: String)? {
        let map: [String: (UInt32, String)] = [
            "space": (49, "Space"), "return": (36, "Return"), "enter": (36, "Return"),
            "tab": (48, "Tab"), "esc": (53, "Esc"), "escape": (53, "Esc"),
            "delete": (51, "Delete"), "backspace": (51, "Delete"),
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
            "f1": (122, "F1"), "f2": (120, "F2"), "f3": (99, "F3"), "f4": (118, "F4"),
            "f5": (96, "F5"), "f6": (97, "F6"), "f7": (98, "F7"), "f8": (100, "F8"),
            "f9": (101, "F9"), "f10": (109, "F10"), "f11": (103, "F11"), "f12": (111, "F12"),
            "f13": (105, "F13"), "f14": (107, "F14"), "f15": (113, "F15"),
            "f16": (106, "F16"), "f17": (64, "F17"), "f18": (79, "F18"),
            "f19": (80, "F19"), "f20": (90, "F20"),
        ]
        guard let entry = map[name] else { return nil }
        return (entry.0, entry.1)
    }
}

final class GlobalHotkey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var onPress: (() -> Void)?
    private var onRelease: (() -> Void)?
    private static let signature: OSType = 0x5452_4F54

    @discardableResult
    func register(_ spec: HotkeySpec, onPress: @escaping () -> Void,
                  onRelease: (() -> Void)? = nil) -> Bool {
        unregister()
        self.onPress = onPress
        self.onRelease = onRelease
        let eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let installStatus = eventTypes.withUnsafeBufferPointer { buffer in
            InstallEventHandler(GetApplicationEventTarget(), hotkeyHandler, buffer.count,
                                buffer.baseAddress, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        }
        guard installStatus == noErr else { return false }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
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
        case UInt32(kEventHotKeyPressed): onPress?()
        case UInt32(kEventHotKeyReleased): onRelease?()
        default: break
        }
    }

    deinit { unregister() }
}

private let hotkeyHandler: EventHandlerUPP = { _, event, userData in
    guard let userData, let event else { return noErr }
    let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
    hotkey.fire(eventKind: UInt32(GetEventKind(event)))
    return noErr
}
