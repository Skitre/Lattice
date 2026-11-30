import Carbon
import Foundation
import LatticeCore

/// Built-in global shortcut actions for layout, navigation, stacking, zoom, and window management.
public enum HotKeyAction: UInt32, CaseIterable, Identifiable, Sendable {
    case layoutGrid = 1
    case layoutColumns = 2
    case layoutRows = 3
    case layoutSide = 4

    case focusLeft = 10
    case focusRight = 11
    case focusUp = 12
    case focusDown = 13

    case swapLeft = 20
    case swapRight = 21
    case swapUp = 22
    case swapDown = 23

    case promoteToMain = 30
    case toggleZoom = 31
    case stackPrev = 32
    case stackNext = 33
    case moveToNextScreen = 34

    case retile = 40
    case toggleFloatWindow = 41
    case togglePause = 42
    case toggleOverview = 43

    public var id: UInt32 { rawValue }

    public var storageKey: String {
        switch self {
        case .layoutGrid: "layoutGrid"
        case .layoutColumns: "layoutColumns"
        case .layoutRows: "layoutRows"
        case .layoutSide: "layoutSide"
        case .focusLeft: "focusLeft"
        case .focusRight: "focusRight"
        case .focusUp: "focusUp"
        case .focusDown: "focusDown"
        case .swapLeft: "swapLeft"
        case .swapRight: "swapRight"
        case .swapUp: "swapUp"
        case .swapDown: "swapDown"
        case .promoteToMain: "promoteToMain"
        case .toggleZoom: "toggleZoom"
        case .stackPrev: "stackPrev"
        case .stackNext: "stackNext"
        case .moveToNextScreen: "moveToNextScreen"
        case .retile: "retile"
        case .toggleFloatWindow: "toggleFloatWindow"
        case .togglePause: "togglePause"
        case .toggleOverview: "toggleOverview"
        }
    }

    public var title: String {
        switch self {
        case .layoutGrid: "切换为网格布局"
        case .layoutColumns: "切换为分栏布局"
        case .layoutRows: "切换为分行布局"
        case .layoutSide: "切换为侧栏布局"
        case .focusLeft: "聚焦左侧窗口"
        case .focusRight: "聚焦右侧窗口"
        case .focusUp: "聚焦上方窗口"
        case .focusDown: "聚焦下方窗口"
        case .swapLeft: "与左侧窗口交换"
        case .swapRight: "与右侧窗口交换"
        case .swapUp: "与上方窗口交换"
        case .swapDown: "与下方窗口交换"
        case .promoteToMain: "将当前窗口推入主区块"
        case .toggleZoom: "专注铺满 / 还原当前窗口"
        case .stackPrev: "切换区块内上一个窗口"
        case .stackNext: "切换区块内下一个窗口"
        case .moveToNextScreen: "将当前窗口移至下一块屏幕"
        case .retile: "立即重排当前屏幕"
        case .toggleFloatWindow: "切换当前窗口临时浮动"
        case .togglePause: "暂停 / 恢复平铺"
        case .toggleOverview: "打开 / 关闭按框总览面板"
        }
    }

    public var shortcutLabel: String {
        defaultShortcut.displayLabel
    }

    public var defaultShortcut: ShortcutCombo {
        ShortcutCombo(keyCode: defaultKeyCode, modifiers: defaultModifiers)
    }

    private var defaultKeyCode: UInt32 {
        switch self {
        case .layoutGrid: UInt32(kVK_ANSI_1)
        case .layoutColumns: UInt32(kVK_ANSI_2)
        case .layoutRows: UInt32(kVK_ANSI_3)
        case .layoutSide: UInt32(kVK_ANSI_4)
        case .focusLeft, .swapLeft: UInt32(kVK_LeftArrow)
        case .focusRight, .swapRight: UInt32(kVK_RightArrow)
        case .focusUp, .swapUp: UInt32(kVK_UpArrow)
        case .focusDown, .swapDown: UInt32(kVK_DownArrow)
        case .promoteToMain: UInt32(kVK_Return)
        case .toggleZoom: UInt32(kVK_ANSI_M)
        case .stackPrev: UInt32(kVK_ANSI_LeftBracket)
        case .stackNext: UInt32(kVK_ANSI_RightBracket)
        case .moveToNextScreen: UInt32(kVK_ANSI_N)
        case .retile: UInt32(kVK_ANSI_R)
        case .toggleFloatWindow: UInt32(kVK_ANSI_F)
        case .togglePause: UInt32(kVK_ANSI_P)
        case .toggleOverview: UInt32(kVK_Space)
        }
    }

    private var defaultModifiers: UInt32 {
        switch self {
        case .swapLeft, .swapRight, .swapUp, .swapDown:
            UInt32(controlKey | optionKey | shiftKey)
        default:
            UInt32(controlKey | optionKey)
        }
    }
}

/// Reads enabled macOS system symbolic shortcuts from `com.apple.symbolichotkeys` for conflict warnings.
public enum SystemHotKeyScanner {
    public static func readEnabledSystemHotKeys() -> [SystemHotKeyEntry] {
        guard let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys")
        else {
            return []
        }

        var entries: [SystemHotKeyEntry] = []
        for (id, rawValue) in dict {
            guard let entryDict = rawValue as? [String: Any] else { continue }
            let enabled = (entryDict["enabled"] as? Bool)
                ?? ((entryDict["enabled"] as? NSNumber)?.boolValue ?? true)
            guard enabled,
                  let valueDict = entryDict["value"] as? [String: Any],
                  let params = valueDict["parameters"] as? [NSNumber],
                  params.count >= 3
            else {
                continue
            }

            let vk = params[1].intValue
            guard vk >= 0, vk != 65535 else { continue }
            let cgFlags = UInt64(truncating: params[2])
            let carbonMods = ShortcutCombo.carbonModifiers(fromCGEventFlags: cgFlags)
            let combo = ShortcutCombo(keyCode: UInt32(vk), modifiers: carbonMods)
            guard combo.hasModifier || combo.isFunctionKey else { continue }

            entries.append(
                SystemHotKeyEntry(
                    id: id,
                    name: ShortcutConflictChecker.symbolicHotKeyName(for: id),
                    combo: combo
                )
            )
        }
        return entries
    }
}

/// Manages global Carbon hotkeys without requiring Input Monitoring permissions.
@MainActor
public final class HotKeyCenter {
    public var onAction: (@MainActor (HotKeyAction) -> Void)?
    public var onCustomKey: (@MainActor (String) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var customKeyMap: [UInt32: String] = [:]
    private let signature: OSType = 0x4C54_4345 // 'LTCE'
    private let customKeyBaseID: UInt32 = 10_000

    public init() {}

    public func registerAll() {
        var defaults: [HotKeyAction: ShortcutCombo] = [:]
        for action in HotKeyAction.allCases {
            defaults[action] = action.defaultShortcut
        }
        _ = register(bindings: defaults)
    }

    @discardableResult
    public func register(bindings: [HotKeyAction: ShortcutCombo]) -> Set<HotKeyAction> {
        register(bindings: bindings, customBindings: [:]).failedActions
    }

    @discardableResult
    public func register(
        bindings: [HotKeyAction: ShortcutCombo],
        customBindings: [String: ShortcutCombo]
    ) -> (failedActions: Set<HotKeyAction>, failedCustomKeys: Set<String>) {
        unregisterAll()
        guard !bindings.isEmpty || !customBindings.isEmpty else {
            return ([], [])
        }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.eventHandler,
            1,
            &eventSpec,
            refcon,
            &eventHandlerRef
        )
        guard installStatus == noErr else {
            return (Set(bindings.keys), Set(customBindings.keys))
        }

        var failedActions: Set<HotKeyAction> = []
        for action in bindings.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let combo = bindings[action] else { continue }
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
            let status = RegisterEventHotKey(
                combo.keyCode,
                combo.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )
            if status == noErr, let hotKeyRef {
                hotKeyRefs.append(hotKeyRef)
            } else {
                failedActions.insert(action)
            }
        }

        var failedCustomKeys: Set<String> = []
        for (offset, key) in customBindings.keys.sorted().enumerated() {
            guard let combo = customBindings[key] else { continue }
            let numericID = customKeyBaseID + UInt32(offset)
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: signature, id: numericID)
            let status = RegisterEventHotKey(
                combo.keyCode,
                combo.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )
            if status == noErr, let hotKeyRef {
                hotKeyRefs.append(hotKeyRef)
                customKeyMap[numericID] = key
            } else {
                failedCustomKeys.insert(key)
            }
        }

        return (failedActions, failedCustomKeys)
    }

    public func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        customKeyMap.removeAll()

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private static let eventHandler: EventHandlerUPP = { _, eventRef, userData in
        guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr else { return OSStatus(eventNotHandledErr) }

        let sig = hotKeyID.signature
        let keyID = hotKeyID.id
        let rawAddress = Int(bitPattern: userData)

        return MainActor.assumeIsolated {
            guard let ptr = UnsafeMutableRawPointer(bitPattern: rawAddress) else {
                return OSStatus(eventNotHandledErr)
            }
            let center = Unmanaged<HotKeyCenter>.fromOpaque(ptr).takeUnretainedValue()
            guard sig == center.signature else {
                return OSStatus(eventNotHandledErr)
            }
            if let action = HotKeyAction(rawValue: keyID) {
                center.onAction?(action)
                return noErr
            }
            if let customKey = center.customKeyMap[keyID] {
                center.onCustomKey?(customKey)
                return noErr
            }
            return OSStatus(eventNotHandledErr)
        }
    }
}
