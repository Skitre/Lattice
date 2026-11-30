import Foundation
import LatticeCore
import Observation

/// Serializable user preferences for Lattice.
public struct AppPreferences: Codable, Equatable, Sendable {
    public var tilingConfig: TilingConfig
    public var defaultLayoutMode: LayoutMode
    public var screenLayouts: [String: LayoutMode]
    public var screenMaxTiles: [String: Int]
    public var screenSplitWeights: [String: SplitWeights]
    public var disabledScreenIDs: Set<String>
    public var floatRules: [FloatRule]
    public var borderEnabled: Bool
    public var borderWidth: Double
    public var borderCornerRadius: Double
    public var borderColorHex: String
    public var stackHoverBarEnabled: Bool
    public var hotKeysEnabled: Bool
    public var customShortcuts: [String: ShortcutCombo]
    public var disabledShortcutActions: Set<String>
    public var isPaused: Bool

    public init(
        tilingConfig: TilingConfig = TilingConfig(),
        defaultLayoutMode: LayoutMode = .grid,
        screenLayouts: [String: LayoutMode] = [:],
        screenMaxTiles: [String: Int] = [:],
        screenSplitWeights: [String: SplitWeights] = [:],
        disabledScreenIDs: Set<String> = [],
        floatRules: [FloatRule] = [],
        borderEnabled: Bool = true,
        borderWidth: Double = 3.0,
        borderCornerRadius: Double = 10.0,
        borderColorHex: String = "#3B82F6",
        stackHoverBarEnabled: Bool = true,
        hotKeysEnabled: Bool = true,
        customShortcuts: [String: ShortcutCombo] = [:],
        disabledShortcutActions: Set<String> = [],
        isPaused: Bool = false
    ) {
        self.tilingConfig = tilingConfig
        self.defaultLayoutMode = defaultLayoutMode
        self.screenLayouts = screenLayouts
        self.screenMaxTiles = screenMaxTiles
        self.screenSplitWeights = screenSplitWeights
        self.disabledScreenIDs = disabledScreenIDs
        self.floatRules = floatRules
        self.borderEnabled = borderEnabled
        self.borderWidth = borderWidth
        self.borderCornerRadius = borderCornerRadius
        self.borderColorHex = borderColorHex
        self.stackHoverBarEnabled = stackHoverBarEnabled
        self.hotKeysEnabled = hotKeysEnabled
        self.customShortcuts = customShortcuts
        self.disabledShortcutActions = disabledShortcutActions
        self.isPaused = isPaused
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tilingConfig = try container.decodeIfPresent(TilingConfig.self, forKey: .tilingConfig) ?? TilingConfig()
        self.defaultLayoutMode = try container.decodeIfPresent(LayoutMode.self, forKey: .defaultLayoutMode) ?? .grid
        self.screenLayouts = try container.decodeIfPresent([String: LayoutMode].self, forKey: .screenLayouts) ?? [:]
        self.screenMaxTiles = try container.decodeIfPresent([String: Int].self, forKey: .screenMaxTiles) ?? [:]
        self.screenSplitWeights = try container.decodeIfPresent([String: SplitWeights].self, forKey: .screenSplitWeights) ?? [:]
        self.disabledScreenIDs = try container.decodeIfPresent(Set<String>.self, forKey: .disabledScreenIDs) ?? []
        self.floatRules = try container.decodeIfPresent([FloatRule].self, forKey: .floatRules) ?? []
        self.borderEnabled = try container.decodeIfPresent(Bool.self, forKey: .borderEnabled) ?? true
        self.borderWidth = try container.decodeIfPresent(Double.self, forKey: .borderWidth) ?? 3.0
        self.borderCornerRadius = try container.decodeIfPresent(Double.self, forKey: .borderCornerRadius) ?? 10.0
        self.borderColorHex = try container.decodeIfPresent(String.self, forKey: .borderColorHex) ?? "#3B82F6"
        self.stackHoverBarEnabled = try container.decodeIfPresent(Bool.self, forKey: .stackHoverBarEnabled) ?? true
        self.hotKeysEnabled = try container.decodeIfPresent(Bool.self, forKey: .hotKeysEnabled) ?? true
        self.customShortcuts = try container.decodeIfPresent([String: ShortcutCombo].self, forKey: .customShortcuts) ?? [:]
        self.disabledShortcutActions = try container.decodeIfPresent(Set<String>.self, forKey: .disabledShortcutActions) ?? []
        self.isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
    }
}

/// Manages JSON persistence for preferences and learned minimum window sizes.
@MainActor
@Observable
public final class PreferencesStore {
    public var preferences: AppPreferences {
        didSet { savePreferences() }
    }

    public private(set) var minSizeCache: MinimumSizeCache
    public private(set) var setups: [WorkspaceSetup]

    private let preferencesURL: URL
    private let minSizesURL: URL
    private let setupsURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseDirectory: URL? = nil) {
        let dir = baseDirectory ?? Self.defaultSupportDirectory()
        self.preferencesURL = dir.appendingPathComponent("preferences.json")
        self.minSizesURL = dir.appendingPathComponent("min-sizes.json")
        self.setupsURL = dir.appendingPathComponent("setups.json")

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()

        if let data = try? Data(contentsOf: preferencesURL),
           let loaded = try? decoder.decode(AppPreferences.self, from: data)
        {
            self.preferences = loaded
        } else {
            self.preferences = AppPreferences()
        }

        if let data = try? Data(contentsOf: setupsURL),
           let loadedSetups = try? decoder.decode([WorkspaceSetup].self, from: data)
        {
            self.setups = loadedSetups
        } else {
            self.setups = []
        }

        if let data = try? Data(contentsOf: minSizesURL),
           let loadedCache = try? decoder.decode(MinimumSizeCache.self, from: data)
        {
            self.minSizeCache = loadedCache
            if let cleanedData = try? encoder.encode(loadedCache), cleanedData != data {
                saveMinSizes()
            }
        } else {
            self.minSizeCache = MinimumSizeCache()
        }
    }

    public func layoutMode(for displayID: DisplayID) -> LayoutMode {
        preferences.screenLayouts[String(displayID)] ?? preferences.defaultLayoutMode
    }

    public func setLayoutMode(_ mode: LayoutMode, for displayID: DisplayID) {
        let key = String(displayID)
        preferences.screenLayouts[key] = mode
        if mode != .free {
            preferences.disabledScreenIDs.remove(key)
        }
    }

    public func maxTiles(for displayID: DisplayID) -> Int {
        let stored = preferences.screenMaxTiles[String(displayID)] ?? preferences.tilingConfig.defaultMaxTiles
        return min(5, max(1, stored))
    }

    public func setMaxTiles(_ limit: Int, for displayID: DisplayID) {
        preferences.screenMaxTiles[String(displayID)] = min(5, max(1, limit))
    }

    public func isDisplayEnabled(_ displayID: DisplayID) -> Bool {
        layoutMode(for: displayID) != .free && !preferences.disabledScreenIDs.contains(String(displayID))
    }

    public func setDisplayEnabled(_ enabled: Bool, for displayID: DisplayID) {
        let key = String(displayID)
        if enabled {
            preferences.disabledScreenIDs.remove(key)
            if layoutMode(for: displayID) == .free {
                let fallback = preferences.defaultLayoutMode == .free ? .grid : preferences.defaultLayoutMode
                preferences.screenLayouts[key] = fallback
            }
        } else {
            preferences.disabledScreenIDs.insert(key)
        }
    }

    public func splitWeights(for displayID: DisplayID) -> SplitWeights {
        preferences.screenSplitWeights[String(displayID)]
            ?? SplitWeights(sideMainRatio: preferences.tilingConfig.sideMainRatio)
    }

    public func setSplitWeights(_ weights: SplitWeights, for displayID: DisplayID) {
        preferences.screenSplitWeights[String(displayID)] = weights
    }

    public func resetSplitWeights(for displayID: DisplayID) {
        preferences.screenSplitWeights.removeValue(forKey: String(displayID))
    }

    public func addFloatRule(bundleID: String, appName: String, titleContains: String? = nil) {
        let trimmed = titleContains?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = (trimmed?.isEmpty ?? true) ? nil : trimmed
        let alreadyExists = preferences.floatRules.contains {
            $0.bundleID == bundleID && ($0.titleContains ?? "") == (normalizedTitle ?? "")
        }
        guard !alreadyExists else { return }
        preferences.floatRules.append(
            FloatRule(bundleID: bundleID, appName: appName, titleContains: normalizedTitle, isEnabled: true)
        )
    }

    public func updateFloatRule(id: UUID, titleContains: String?) {
        guard let index = preferences.floatRules.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = titleContains?.trimmingCharacters(in: .whitespacesAndNewlines)
        preferences.floatRules[index].titleContains = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    public func shortcut(for actionKey: String, default defaultCombo: ShortcutCombo) -> ShortcutCombo? {
        if preferences.disabledShortcutActions.contains(actionKey) {
            return nil
        }
        return preferences.customShortcuts[actionKey] ?? defaultCombo
    }

    public func setShortcut(_ combo: ShortcutCombo?, for actionKey: String, default defaultCombo: ShortcutCombo) {
        if let combo {
            preferences.disabledShortcutActions.remove(actionKey)
            if combo == defaultCombo {
                preferences.customShortcuts.removeValue(forKey: actionKey)
            } else {
                preferences.customShortcuts[actionKey] = combo
            }
        } else {
            preferences.customShortcuts.removeValue(forKey: actionKey)
            preferences.disabledShortcutActions.insert(actionKey)
        }
    }

    public func resetShortcut(for actionKey: String) {
        preferences.disabledShortcutActions.remove(actionKey)
        preferences.customShortcuts.removeValue(forKey: actionKey)
    }

    public func resetAllShortcuts() {
        preferences.disabledShortcutActions.removeAll()
        preferences.customShortcuts.removeAll()
    }

    public func removeFloatRule(id: UUID) {
        preferences.floatRules.removeAll { $0.id == id }
    }

    public func toggleFloatRule(id: UUID) {
        guard let index = preferences.floatRules.firstIndex(where: { $0.id == id }) else { return }
        preferences.floatRules[index].isEnabled.toggle()
    }

    public func removeFloatRules(forBundleID bundleID: String) {
        preferences.floatRules.removeAll { $0.bundleID == bundleID }
    }

    @discardableResult
    public func recordBounceBack(
        bundleID: String?,
        requested: Rect,
        actual: Rect,
        confirmThreshold: Int = 2
    ) -> Bool {
        let changed = minSizeCache.recordObservedBounceBack(
            bundleID: bundleID,
            requested: requested,
            actual: actual,
            confirmThreshold: confirmThreshold
        )
        if changed {
            saveMinSizes()
        }
        return changed
    }

    public func resetMinSizes() {
        minSizeCache.reset()
        saveMinSizes()
    }

    public func addSetup(_ setup: WorkspaceSetup) {
        setups.append(setup)
        saveSetups()
    }

    public func updateSetup(_ setup: WorkspaceSetup) {
        guard let index = setups.firstIndex(where: { $0.id == setup.id }) else { return }
        setups[index] = setup
        saveSetups()
    }

    public func removeSetup(id: UUID) {
        let before = setups.count
        setups.removeAll { $0.id == id }
        if setups.count != before {
            saveSetups()
        }
    }

    public func renameSetup(
        id: UUID,
        name: String,
        iconName: String? = nil,
        launchMissingApps: Bool? = nil
    ) {
        guard let index = setups.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            setups[index].name = trimmed
        }
        if let iconName {
            setups[index].iconName = iconName
        }
        if let launchMissingApps {
            setups[index].launchMissingApps = launchMissingApps
        }
        setups[index].updatedAt = Date()
        saveSetups()
    }

    public func setSetupShortcut(_ combo: ShortcutCombo?, for id: UUID) {
        guard let index = setups.firstIndex(where: { $0.id == id }) else { return }
        setups[index].shortcut = combo
        setups[index].updatedAt = Date()
        saveSetups()
    }

    private func savePreferences() {
        ensureDirectory()
        guard let data = try? encoder.encode(preferences) else { return }
        try? data.write(to: preferencesURL, options: .atomic)
    }

    private func saveMinSizes() {
        ensureDirectory()
        guard let data = try? encoder.encode(minSizeCache) else { return }
        try? data.write(to: minSizesURL, options: .atomic)
    }

    private func saveSetups() {
        ensureDirectory()
        guard let data = try? encoder.encode(setups) else { return }
        try? data.write(to: setupsURL, options: .atomic)
    }

    private func ensureDirectory() {
        let dir = preferencesURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private static func defaultSupportDirectory() -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Lattice", isDirectory: true)
    }
}
