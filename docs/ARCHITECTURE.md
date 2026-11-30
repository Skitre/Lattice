# Lattice Architecture

Lattice uses a strict 4-layer unidirectional dependency graph enforced by SwiftPM targets:

```text
LatticeApp (UI & Overlay)
   └── LatticeOrchestrator (Scheduling & Persistence)
          ├── LatticeCore (Pure Swift Domain Engine, zero AppKit)
          └── LatticeSystem (Public macOS APIs)
                 └── LatticeCore
```

## Layers

1. **`LatticeCore`**
   - Pure Swift + `Foundation` value types (`Sendable`, `Codable`, `Equatable`).
   - `Geometry`: `Point`, `Size`, `Rect`, `EdgeInsets`.
   - `LayoutEngine` + `MinSizeSolver`: Deterministic `Grid`, `Columns`, `Rows`, `Side`, and `Free` mode handling, proportional min-size constraint solving, overflow handling, and normalized preview layout math (`normalizedTileRects`).
   - `SplitResizer`: Interactive divider detection, projection (`projectedFrame`), and split-weight updates across shared tile edges.
   - `RuleEngine`: Classifies windows as tileable vs. floating (system overlays, non-standard roles, non-resizable, minimized, full-screen, tiny popups, per-app rules, title-keyword `titleContains` rules, and temporary floats).
   - `WorkspaceState` + `MinimumSizeStore`: Tracks per-display layout selection, tile limits, window stacking & ordering, and sanitized learned minimum sizes.
   - `WorkspaceSetup` + `SetupMatcher`: Models multi-display workspace presets and performs deterministic display/window matching, cross-display move planning, and missing-app launch planning.
   - `Shortcuts`: `ShortcutCombo` representation and `ShortcutConflictChecker` for duplicate and system shortcut detection.

2. **`LatticeSystem`** (`@MainActor` isolated, public APIs only)
   - `DisplayGeometry`: Reads `NSScreen.screens` and converts between AppKit (bottom-left origin) and Accessibility/CoreGraphics (top-left origin) using the primary display height (`NSScreen.screens.first?.frame.height`).
   - `PermissionManager`: Queries `AXIsProcessTrusted`, triggers `"AXTrustedCheckOptionPrompt"`, and polls readiness.
   - `AccessibilityClient`: Safe `AXUIElement` wrapper with messaging timeout, temporary `AXEnhancedUserInterface` toggle around resize/move for Electron/Chromium compatibility, two-pass `size -> position -> size` apply, and actual frame read-back.
   - `LiveFramePusher`: Parallel per-PID `.userInteractive` Accessibility frame pushing with latest-frame-wins coalescing and session-scoped `AXEnhancedUserInterface` suppression for smooth live divider resizing.
   - `WindowEnumerator`: Combines `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` and per-PID `AXUIElement` frame matching to avoid private `_AXUIElementGetWindow` and skip off-Space windows.
   - `WindowObserver`: Subscribes to `NSWorkspace`, `NSScreen`, screen lock/unlock (`DistributedNotificationCenter`), Stage Manager state (`SystemEnvironment`), and per-PID `AXObserver` events with debounce and self-mutation suppression.
   - `MouseMonitor`: Tracks drag-and-drop and live divider resize gestures globally.
   - `HotKeyCenter` + `SystemHotKeyScanner`: Registers customizable global shortcuts via Carbon `RegisterEventHotKey` and reads enabled `com.apple.symbolichotkeys` entries for conflict warnings.
   - `LaunchAtLogin`: Wraps `SMAppService.mainApp`.

3. **`LatticeOrchestrator`**
   - `PreferencesStore`: JSON persistence under `~/Library/Application Support/Lattice/` (`preferences.json`, `min-sizes.json`, `setups.json`).
   - `OverviewModels`: Snapshot and action models shared with the Overview panel and Stack Hover Bar.
   - `TilingController`: Bridges system events, drag-and-drop, live divider resizing, screen lock/unlock cooldown, title-keyword float rules, Work Setups capture/restore/launch routing, and user commands to `LayoutEngine`, performs diff-only updates, learns min-size bounce-backs, and publishes border/hover/overview state.

4. **`LatticeApp`**
   - Menu bar status item (`LSUIElement = true`), `MenuBarView`, `SettingsView`, `OnboardingView`, `MiniLayoutThumbnail`, and `AppIconCache`.
   - Floating non-activating overlays and panels: `BorderOverlay`, `DropHighlightOverlay`, `StackHoverBarOverlay`, and `OverviewPanel`.

## Roadmap Status

- **Implemented**: 5 layout modes (`Grid`, `Columns`, `Rows`, `Side`, `Free`), per-display independent settings, Work Setups (multi-display presets with auto-launch and custom shortcuts), tile stacking, Stack Hover Bar, Per-Display × Per-Tile Overview Panel, drag-and-drop stacking/swapping/edge-splitting, parallel live divider resizing, min-size solver & bounce-back learning, per-app/title-keyword/temporary float rules, customizable global shortcuts with macOS conflict detection, lock cooldown, Stage Manager detection, focus border overlay, menu bar, settings, and onboarding.
- **Planned**: Hover-focus & inactive-window dimming, shortcut cheat sheet, multi-language localization, and DMG/Homebrew distribution.
