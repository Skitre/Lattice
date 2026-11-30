import Foundation

/// Serializable keyCode + Carbon modifier flags combination for global shortcuts.
public struct ShortcutCombo: Codable, Equatable, Hashable, Sendable {
    public static let commandFlag: UInt32 = 1 << 8
    public static let shiftFlag: UInt32 = 1 << 9
    public static let optionFlag: UInt32 = 1 << 11
    public static let controlFlag: UInt32 = 1 << 12
    public static let supportedModifiersMask: UInt32 = commandFlag | shiftFlag | optionFlag | controlFlag

    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.supportedModifiersMask
    }

    public var hasModifier: Bool {
        (modifiers & Self.supportedModifiersMask) != 0
    }

    public var isFunctionKey: Bool {
        Self.functionKeyLabels[keyCode] != nil
    }

    public var displayLabel: String {
        var prefix = ""
        if (modifiers & Self.controlFlag) != 0 { prefix += "⌃" }
        if (modifiers & Self.optionFlag) != 0 { prefix += "⌥" }
        if (modifiers & Self.shiftFlag) != 0 { prefix += "⇧" }
        if (modifiers & Self.commandFlag) != 0 { prefix += "⌘" }
        return prefix + Self.keyLabel(for: keyCode)
    }

    /// Converts CGEventFlags / NSEvent.ModifierFlags bits into Carbon modifier bits.
    public static func carbonModifiers(fromCGEventFlags flags: UInt64) -> UInt32 {
        var result: UInt32 = 0
        if (flags & 0x0004_0000) != 0 { result |= controlFlag }
        if (flags & 0x0008_0000) != 0 { result |= optionFlag }
        if (flags & 0x0002_0000) != 0 { result |= shiftFlag }
        if (flags & 0x0010_0000) != 0 { result |= commandFlag }
        return result
    }

    private static let functionKeyLabels: [UInt32: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4",
        96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    private static let specialKeyLabels: [UInt32: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H",
        34: "I", 38: "J", 40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P",
        12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X",
        16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7",
        28: "8", 25: "9",
        36: "↩", 76: "⌤", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        33: "[", 30: "]", 27: "-", 24: "=", 41: ";", 39: "'",
        43: ",", 47: ".", 44: "/", 42: "\\", 50: "`",
    ]

    private static func keyLabel(for keyCode: UInt32) -> String {
        if let label = specialKeyLabels[keyCode] ?? functionKeyLabels[keyCode] {
            return label
        }
        return "Key\(keyCode)"
    }
}

/// Enabled macOS system symbolic hotkey entry parsed from `com.apple.symbolichotkeys`.
public struct SystemHotKeyEntry: Equatable, Sendable {
    public var id: String
    public var name: String
    public var combo: ShortcutCombo

    public init(id: String, name: String, combo: ShortcutCombo) {
        self.id = id
        self.name = name
        self.combo = combo
    }
}

/// Describes a detected shortcut conflict with another Lattice action, macOS system hotkey, or registration failure.
public struct ShortcutConflict: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case duplicateAction
        case systemSymbolicHotKey
        case registrationFailed
    }

    public var kind: Kind
    public var message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// Evaluates internal duplicates and macOS system hotkey collisions cleanly in pure Swift.
public enum ShortcutConflictChecker {
    public static func symbolicHotKeyName(for id: String) -> String {
        switch id {
        case "28", "29", "30", "31", "184": "系统截屏 / 录屏"
        case "32": "系统调度中心"
        case "33": "应用程序窗口"
        case "36": "显示桌面"
        case "52": "显示/隐藏程序坞"
        case "60": "切换上一个输入法"
        case "61": "切换下一个输入法"
        case "64": "聚焦搜索 (Spotlight)"
        case "65": "访达搜索窗口"
        case "79", "80": "向左移动一个空间"
        case "81", "82": "向右移动一个空间"
        case "118", "119", "120", "121", "122", "123", "124", "125", "126", "127": "切换桌面空间"
        case "160": "启动台"
        case "163": "显示通知中心"
        default: "系统快捷键 (#\(id))"
        }
    }

    public static func findInternalDuplicates(
        bindings: [String: ShortcutCombo],
        actionTitles: [String: String]
    ) -> [String: ShortcutConflict] {
        var groups: [ShortcutCombo: [String]] = [:]
        for (key, combo) in bindings {
            groups[combo, default: []].append(key)
        }

        var conflicts: [String: ShortcutConflict] = [:]
        for (_, keys) in groups where keys.count > 1 {
            for key in keys {
                let peers = keys
                    .filter { $0 != key }
                    .sorted()
                    .map { actionTitles[$0] ?? $0 }
                conflicts[key] = ShortcutConflict(
                    kind: .duplicateAction,
                    message: "与应用内「\(peers.joined(separator: "、"))」重复"
                )
            }
        }
        return conflicts
    }

    public static func matchSystemHotKey(
        combo: ShortcutCombo,
        systemHotKeys: [SystemHotKeyEntry]
    ) -> ShortcutConflict? {
        guard let matched = systemHotKeys.first(where: { $0.combo == combo }) else {
            return nil
        }
        return ShortcutConflict(
            kind: .systemSymbolicHotKey,
            message: "与系统「\(matched.name)」冲突"
        )
    }
}
