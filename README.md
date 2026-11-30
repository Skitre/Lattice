# Lattice

An open-source, MIT-licensed, native macOS tiling window manager built cleanly with Swift 6, SwiftUI, and AppKit using only public macOS APIs (`Accessibility`, `CoreGraphics`, `Carbon`, `ServiceManagement`).

## Features

- **5 Layout Modes**: `Grid`, `Columns`, `Rows`, `Side` (main + stacked side column), and `Free` (untiled mode)
- **Per-Display Independent Configuration**: Each connected screen remembers its own layout mode, tile limit (`maxTiles`), tiling enable/disable state, and custom split weights
- **Work Setups (Workspace Presets)**: Capture multi-display layouts, split weights, stacked window slots, and active tabs into named presets (`setups.json`); restore with one click or a custom global shortcut, auto-matching disconnected/replugged monitors, optionally launching missing apps into reserved slots, and gently keeping unlisted open windows
- **Tile Stacking, Stack Hover Bar & Overview Panel**:
  - Stack multiple windows inside a single tile and cycle with `⌃⌥[` / `⌃⌥]`
  - Floating per-tile **Stack Hover Bar** pill to preview, switch, unstack, or drag windows across tiles and displays
  - **Per-Display × Per-Tile Overview Panel** (`⌃⌥Space` or menu bar) with proportional layout previews, keyboard navigation, and drag-and-drop reorganization
- **Direct Manipulation & Parallel Live Divider Resizing**:
  - Drag a window onto a tile to stack, hold `⌘` to swap, or drop onto edge zones to split out a new tile (cross-display supported)
  - Drag shared tile dividers for smooth live proportion resizing via zero-readback cursor projection and parallel per-PID Accessibility pushes (`LiveFramePusher`), keeping stacked background windows synchronized
- **Minimum Size Constraint Solver & Bounce-Back Learning**: Proportional min-size solving with threshold sanitization and overflow handling
- **Floating Rules**: Built-in filtering for dialogs, sheets, non-resizable, minimized, and full-screen windows, plus per-app, window title-keyword (`titleContains`), and temporary per-window float rules (`⌃⌥F`)
- **Customizable Global Shortcuts & Conflict Detection**: All 21 global shortcuts can be recorded in Settings with automatic duplicate and macOS symbolic hotkey (`com.apple.symbolichotkeys`) conflict warnings:
  - `⌃⌥1` / `⌃⌥2` / `⌃⌥3` / `⌃⌥4` — Grid / Columns / Rows / Side
  - `⌃⌥←` / `⌃⌥→` / `⌃⌥↑` / `⌃⌥↓` — Focus adjacent tile
  - `⌃⌥⇧←` / `⌃⌥⇧→` / `⌃⌥⇧↑` / `⌃⌥⇧↓` — Swap with adjacent tile
  - `⌃⌥[` / `⌃⌥]` — Cycle previous / next window in stacked tile
  - `⌃⌥↩` — Promote focused window to main tile
  - `⌃⌥M` — Toggle focus zoom
  - `⌃⌥N` — Move window to next display
  - `⌃⌥Space` — Toggle Per-Display × Per-Tile Overview Panel
  - `⌃⌥R` — Retile current display
  - `⌃⌥F` — Toggle temporary float on focused window
  - `⌃⌥P` — Pause / Resume tiling
- **System Integration & Polish**: Focus border overlay, screen lock/unlock cooldown, Stage Manager detection warning, menu bar popover, tabbed Settings window, launch at login, and Accessibility onboarding

## Requirements

- macOS 15.0+
- Apple Swift 6.0+ (Xcode or Swift Command Line Tools)

## Build, Test & Run

```bash
# Run LatticeCore unit tests (Swift Testing)
make test

# Build & bundle dist/Lattice.app
make bundle

# Build release bundle
make release

# Build, bundle, and launch dist/Lattice.app
make run

# Install to /Applications/Lattice.app and launch
make install
```

## Persistent Accessibility Permission During Local Development

Because `bundle.sh` defaults to ad-hoc signing (`codesign -s -`), macOS TCC treats each rebuild as a new binary and may require re-enabling Accessibility permission in **System Settings → Privacy & Security → Accessibility**.

To keep Accessibility permission across rebuilds:
1. Create a self-signed Code Signing certificate in **Keychain Access** (e.g., named `LatticeDev`).
2. Bundle with:
   ```bash
   LATTICE_SIGN_IDENTITY="LatticeDev" make run
   ```

## Architecture

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for module boundaries and layer responsibilities.

## License

MIT — see [LICENSE](LICENSE).
