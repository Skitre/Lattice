import LatticeCore
import Testing

@Suite("ShortcutCombo & ConflictChecker")
struct ShortcutTests {
    @Test("Formats display labels accurately for modifiers, special keys, and F-keys")
    func displayLabels() {
        let overview = ShortcutCombo(
            keyCode: 49,
            modifiers: ShortcutCombo.controlFlag | ShortcutCombo.optionFlag
        )
        #expect(overview.displayLabel == "⌃⌥Space")
        #expect(overview.hasModifier)

        let swapLeft = ShortcutCombo(
            keyCode: 123,
            modifiers: ShortcutCombo.controlFlag | ShortcutCombo.optionFlag | ShortcutCombo.shiftFlag
        )
        #expect(swapLeft.displayLabel == "⌃⌥⇧←")

        let f5 = ShortcutCombo(keyCode: 96, modifiers: 0)
        #expect(f5.isFunctionKey)
        #expect(f5.displayLabel == "F5")
    }

    @Test("Converts CGEventFlags / NSEvent modifier bits accurately to Carbon flags")
    func cgEventFlagsConversion() {
        #expect(ShortcutCombo.carbonModifiers(fromCGEventFlags: 0x0004_0000) == ShortcutCombo.controlFlag)
        #expect(
            ShortcutCombo.carbonModifiers(fromCGEventFlags: 0x000C_0000)
                == (ShortcutCombo.controlFlag | ShortcutCombo.optionFlag)
        )
        #expect(ShortcutCombo.carbonModifiers(fromCGEventFlags: 0x0010_0000) == ShortcutCombo.commandFlag)
        #expect(
            ShortcutCombo.carbonModifiers(fromCGEventFlags: 0x0018_0000)
                == (ShortcutCombo.optionFlag | ShortcutCombo.commandFlag)
        )
        #expect(ShortcutCombo.carbonModifiers(fromCGEventFlags: 0x0002_0000) == ShortcutCombo.shiftFlag)
    }

    @Test("Detects internal duplicate bindings and ignores distinct shortcuts")
    func internalDuplicateDetection() {
        let shared = ShortcutCombo(keyCode: 15, modifiers: ShortcutCombo.controlFlag | ShortcutCombo.optionFlag)
        let unique = ShortcutCombo(keyCode: 3, modifiers: ShortcutCombo.controlFlag | ShortcutCombo.optionFlag)

        let conflicts = ShortcutConflictChecker.findInternalDuplicates(
            bindings: [
                "retile": shared,
                "toggleZoom": shared,
                "toggleFloatWindow": unique,
            ],
            actionTitles: [
                "retile": "立即重排",
                "toggleZoom": "专注铺满",
                "toggleFloatWindow": "临时浮动",
            ]
        )

        #expect(conflicts["retile"]?.kind == .duplicateAction)
        #expect(conflicts["toggleZoom"]?.kind == .duplicateAction)
        #expect(conflicts["toggleFloatWindow"] == nil)
    }

    @Test("Matches macOS AppleSymbolicHotKeys collisions accurately")
    func systemSymbolicHotKeyCollision() {
        let sysEntries = [
            SystemHotKeyEntry(
                id: "61",
                name: ShortcutConflictChecker.symbolicHotKeyName(for: "61"),
                combo: ShortcutCombo(
                    keyCode: 49,
                    modifiers: ShortcutCombo.carbonModifiers(fromCGEventFlags: 0x000C_0000)
                )
            ),
        ]

        let overviewDefault = ShortcutCombo(
            keyCode: 49,
            modifiers: ShortcutCombo.controlFlag | ShortcutCombo.optionFlag
        )
        let match = ShortcutConflictChecker.matchSystemHotKey(combo: overviewDefault, systemHotKeys: sysEntries)
        #expect(match?.kind == .systemSymbolicHotKey)
        #expect(match?.message.contains("切换下一个输入法") == true)

        let nonConflicting = ShortcutCombo(
            keyCode: 49,
            modifiers: ShortcutCombo.optionFlag | ShortcutCombo.shiftFlag
        )
        #expect(ShortcutConflictChecker.matchSystemHotKey(combo: nonConflicting, systemHotKeys: sysEntries) == nil)
    }
}
