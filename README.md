# Windows 11 for macOS

A Windows 11-style desktop shell and file manager for macOS, built in **Swift 6** with **SwiftUI** and **AppKit**. The two apps share window layout code in this repository and use native macOS APIs (`hidutil`, `CGEventTap`, and `AXUIElement`). No third-party packages or kernel extensions are required.

Designed to run with **System Integrity Protection (SIP) enabled** and switch cleanly between native macOS and the full Windows 11 environment using `./up` and `./down`.

---

## Quick Start (`./up` & `./down`)

```bash
# Enable the full custom Windows 11 desktop shell (snapshots your macOS settings first)
./up

# Restore original macOS (Dock, top Menu Bar, Finder, and built-in keyboard mapping)
./down
```

### Supported Script Flags

| Command | Effect |
|---|---|
| `./up --dry-run` | Preview every `./up` action without modifying system defaults or apps |
| `./up --rebuild` | Force rebuilding `FileExplorer.app` and `Win11Shell.app` before installing |
| `./down --dry-run` | Preview every `./down` restore action without changing system state |
| `./down --keep-apps` | Restore macOS while keeping `/Applications/FileExplorer.app` and `/Applications/Win11Shell.app` |

*(Compatibility wrappers `scripts/up.sh` and `scripts/down.sh` delegate directly to `./up` and `./down`.)*

### What `./up` Snapshots & `./down` Restores

On first run, `./up` saves a one-time backup snapshot to `~/Library/Application Support/HackedpleWin11/backup/` covering:
- `com.apple.dock.plist` & `com.apple.finder.plist` (`CreateDesktop`, `QuitMenuItem`)
- Global defaults (`_HIHideMenuBar`, `NSFileViewer`)
- Built-in MacBook keyboard `hidutil` `Option ↔ Command` swap (`{"Built-In":true}`), reset cleanly by `./down` (`{"UserKeyMapping":[]}`)
- The `Win11Shell` LaunchAgent (`~/Library/LaunchAgents/com.hackedple.win11shell.plist`) and shell log (`~/Library/Logs/Win11Shell.log`), both removed along with `~/Library/Application Support/HackedpleWin11/` by `./down`

### macOS Permissions Checklist

After running `./up` the first time, `./up` prints `--check-permissions` status. Grant these permissions to **Win11 Shell** in **System Settings → Privacy & Security** so global shortcuts, window management, and live thumbnails work everywhere:
1. **Accessibility**: Enable `Win11 Shell` (required for per-window menu bars, window snapping, and right-side caption controls)
2. **Input Monitoring**: Enable `Win11 Shell` (required for native `CGEventTap` Windows 11 shortcuts, solo `Win` key Start Menu tap, and the custom `Alt+Tab` switcher)
3. **Screen & System Audio Recording** enables color matching for window buttons, the temporary desktop cover, and live taskbar and `Alt+Tab` previews.

The local build script signs each release ad hoc. After a rebuild, macOS may ask for the same permissions again.

---

## Shell Architecture & Features

### 1. Windows 11 Taskbar & System Tray (`Win11Shell.app`)
A full-width **48pt Acrylic/Mica taskbar** rendered per display (replaces Apple's hidden Dock, supports fullscreen auto-hide and optional taskbar auto-hide):
- **Center or Left Alignment**: Start button, Search (`Win+S`), Task View (`Win+Tab`), and pinned/running app icons (`FileExplorer` pinned first; Finder hidden).
- **Taskbar Interactions**: Active accent pill, left-click active app to minimize/hide, middle-click to open a new window, **live hover window previews** with per-window close (`✕`), and right-click Jump Lists (New Window, open windows, Pin/Unpin, Quit).
- **Widgets & System Stats Chip**: Live CPU load and memory usage badge opening a System & Widgets flyout.
- **System tray** shows named macOS and app controls with a usable Accessibility action. Click an icon to invoke the native action. The `^` list includes controls without a distinct icon and controls that do not fit. Wi-Fi, sound and battery share the Quick Settings button.
- **Quick Settings Flyout (`Win+A`)**: Interactive Wi-Fi toggle/SSID, Bluetooth status, Dark/Light mode, Hide Top Menu Bar, Auto-Hide Taskbar, Per-Window Menu Bar toggle, Display Brightness slider, Volume slider + mute, Battery status, and live Accessibility / Input Monitoring permission status.
- **Brightness** follows the taskbar that opened Quick Settings. Displays with writable backlights use hardware brightness. Other monitors use a click-through software dimmer from 25% to 100%. Set it to 100%, disconnect the display or quit the shell to remove it.
- **Clock & Calendar Flyout (`Win+N`)**: Live clock, date, and interactive month calendar grid.
- **Show Desktop Sliver (`Win+D`)** & **Taskbar Settings** right-click menu.

### 2. Windows 11 Start Menu (`Win` / Start Button)
- Type immediately after opening Start with the taskbar button, `Win` or `Win+S`. Search ranks prefix matches first. Press `Enter` to launch the selected result.
- 6-column **Pinned** apps grid with Pin/Unpin context actions and **All Apps** alphabetical list
- **Recommended** recent files from `~/Desktop`, `~/Downloads`, and `~/Documents`
- User profile badge and **Power** menu (`Lock`, `Sleep`, `Restart`, `Shut down`, `Sign out`)

### 3. Per-Window Self-Contained Menu Bar, Window Snapping & Right-Side Controls (`— □ ✕`)
`Win11Shell` docks a **34-point bar** above supported third-party windows and manages their frames via `AXUIElement`. File Explorer draws its own controls in the tab row. Snapping and maximizing Explorer reserve space for the bottom taskbar and leave the top of the usable screen available for tabs.
- **App menus** follow the focused window's enabled macOS menus. Extra menus collapse into `•••`. Confirmation dialogs and sheets omit the app menus and maximize controls.
- **Native button covers** match the visible toolbar around each button row. The shell samples the screen above and below the buttons to follow translucent tints, then blends the outer two points into the toolbar.
- **Custom Window Snapper (`WindowSnapManager`)**: Supports `Win+Arrow` snapping, drag-to-edge/corner snapping with a translucent Windows 11 snap preview overlay, per-window restore frames, and automatic startup normalization of visible windows into the Windows 11 work area.
- **Moving and resizing** use a thin outline. Drag the strip to move a window or an outside edge or corner to resize it. Both upper handles follow the outer edges of the title bar down to the native window. The app keeps its contents visible until release, when the shell applies the new size once and anchors the opposite corner. Double-click the strip to maximize or restore a supported window.
- **Right-side caption buttons** follow the actions available on each window.
  - `—` Minimize window
  - `□` / `❐` Maximize/Restore + **Windows 11 Snap Layouts** hover picker (`50/50`, `66/34`, quadrants)
  - `✕` Close window / **quit app on last window** (keeping background tray apps like Outlook, Teams, WhatsApp, OneDrive, and Tailscale alive)

### 4. macOS Dock, Top Menu Bar & Finder Suppression
- Hides Apple's native Dock (`autohide=true`, `autohide-delay=1000`, `autohide-time-modifier=0`, `no-bouncing=true`).
- With menu bar auto-hide and replacement bars enabled, the desktop extends to the top edge on displays without a notch. The pointer stays two points below exposed edges, or ten points during a title drag, and can still cross into a display above. A background check maintains this inset while an app is busy. On macOS 26 and later, an unobstructed sample of the desktop can mask the menu during an edge reveal. The shell skips the cover when a window occupies the top edge. Native fullscreen apps keep the entire screen.
- Sets `FileExplorer.app` (`com.hackedple.fileexplorer`) as the default folder handler (`NSFileViewer`), disables Finder desktop (`CreateDesktop=false`), enables `QuitMenuItem`, and intercepts Finder activations at runtime to redirect straight to `FileExplorer.app`.

### 5. Windows 11 File Explorer (`FileExplorer.app`)
- **Window controls** share the 40-point tab row. Drag the free space to move the window, double-click to maximize or restore, or hover over maximize to select a Snap Layout. Tabs support drag-and-drop reordering and moving to a new window.
- **Dragging** moves Explorer with the pointer. A snap preview appears behind the window only at a screen edge. Releasing at the upper edge maximizes Explorer without starting a native desktop drag. Launching Explorer with `--restore-session` reopens the saved tabs once and keeps the normal startup preference.
- **Navigation** uses a 48-point address row with breadcrumbs, an editable path and scoped search. The sidebar shows pinned folders and mounted drives. Use Up at a drive root to return to **This PC**.
- **View** offers four icon sizes, List, Details, Tiles and Content, with optional grouping and checkboxes. Large folder icons can show the first visible local file's type. Use the Details button for file information or **View → Show → Preview pane** for previews.
- **Destinations** include Home, This PC, Gallery, Network and Trash. Drive names come from macOS.
- **Real Filesystem Engine**: Live `DispatchSource` watching, async copy/move, `/usr/bin/ditto` ZIP compress & extract, Undo/Redo stack, and bidirectional `NSPasteboard` cut/copy/paste.

---

## Native Keyboard Engine & Window Switching

### Modifier Layout (`hidutil` + `CGEventTap`)
On the built-in MacBook keyboard, macOS's native `/usr/bin/hidutil` swaps `Option ↔ Command` at the HID driver layer (`{"Built-In":true}`) so **both the built-in keyboard and external PC keyboards share identical physical modifier positions**:

```text
[ Ctrl ] [ Win ] [ Alt ] [ Space ]
```

`Win11Shell`'s custom `CGEventTap` engine (`CustomKeyboardEngine`) handles all remapping and shortcuts natively in-process:
- **Non-terminal apps**: `Ctrl+<key>` shortcuts map to macOS `Cmd+<key>` (`Ctrl+C`, `Ctrl+V`, `Ctrl+X`, `Ctrl+Z`, `Ctrl+Y` → Redo, `Ctrl+F`, `Ctrl+T`, `Ctrl+W`, etc.), while `Ctrl+Tab` stays native for switching tabs.
- **Terminal apps** (`Terminal`, `iTerm2`, `Ghostty`, `Warp`, `Alacritty`, `kitty`, `WezTerm`, `Hyper`): Raw `Ctrl` is preserved (`Ctrl+C` sends `SIGINT`); use `Win+C` / `Win+V` for copy/paste.
- **Custom `Alt+Tab` Switcher (`AltTabSwitcherController`)**: Native Windows 11 glass card overlay with live window thumbnails, keyboard navigation (`Alt+Tab` / `Alt+Shift+Tab`), click-to-focus, and per-card close (`✕`).

### Global Windows 11 Shortcuts

| Shortcut | Action |
|---|---|
| `Win` (tap) | Toggle Windows 11 Start Menu |
| `Win+S` | Open Start Menu focused on Search |
| `Win+E` | Open / focus `FileExplorer.app` |
| `Win+D` | Toggle Show Desktop |
| `Win+A` | Toggle Quick Settings flyout |
| `Win+N` | Toggle Clock & Calendar flyout |
| `Win+I` | Open System Settings |
| `Win+L` | Lock Screen (`Ctrl+Cmd+Q`) |
| `Win+Tab` | Open Task View (Mission Control) |
| `Win+Shift+S` | Interactive Snipping Tool (clipboard screenshot) |
| `Win+.` | Emoji & Symbols picker |
| `Ctrl+Shift+Esc` | Task Manager (Activity Monitor) |
| `Alt+Tab` / `Alt+Shift+Tab` | Custom live-thumbnail window switcher (`Win11Shell`) |
| `Alt+F4` | Close window / quit app on last window |
| `Win+Left` / `Win+Right` / `Win+Up` | Snap window Left Half / Right Half / Maximize (`WindowSnapManager`) |
| `Win+Down` | Unmaximize window, or minimize if not maximized |
| `Win+Ctrl+Left` / `Win+Ctrl+Right` | Switch Virtual Desktops (macOS Spaces) |
| `Home` / `End` (and `+Shift`) | Line start / end |
| `Ctrl+Home` / `Ctrl+End` (and `+Shift`) | Document start / end |
| `Ctrl+Left` / `Ctrl+Right` (and `+Shift`) | Word jump / select |
| `Alt+Left` / `Alt+Right` | Back / Forward |
| `F5` / `Ctrl+F5` | Refresh / Hard Refresh |

### File Explorer Shortcuts (`FileExplorer.app`)

| Shortcut | Action |
|---|---|
| `Ctrl+T` / `Ctrl+W` / `Ctrl+N` | New Tab / Close Tab / New Window |
| `Ctrl+Shift+N` | New Folder |
| `Ctrl+L` / `Alt+D` | Edit Path / Address Bar |
| `Ctrl+F` | Focus Search |
| `Alt+Left` / `Alt+Right` | Back / Forward |
| `Alt+Up` / `Backspace` | Up One Level |
| `Enter` / `F2` / `Space` | Open / Rename / Quick Look |
| `Alt+Enter` / `Ctrl+I` | Properties Dialog |
| `Ctrl+X` / `Ctrl+C` / `Ctrl+V` | Cut / Copy / Paste |
| `Delete` | Move to Trash |
| `Ctrl+H` | Toggle Hidden Files |
| `F5` / `Ctrl+R` | Refresh |

---

## Repository Layout

```text
.
├── up                              # Full 100% custom Windows 11 environment initializer
├── down                            # Full restore to original macOS
├── Package.swift                   # FileExplorer Swift 6 package
├── Sources/FileExplorer*           # Windows 11 File Explorer app modules
├── Tests/FileExplorerCoreTests/    # FileExplorer unit tests
├── Win11Shell/
│   ├── Package.swift               # Win11Shell Swift 6 package
│   ├── Sources/Win11ShellCore/     # Config, hidutil mapping, keyboard remapper, geometry, close policy, app catalog
│   ├── Sources/Win11ShellApp/      # Taskbar, Start Menu, Quick Settings, Calendar, Alt+Tab, Snap Manager, Per-Window Bar, Bridges
│   └── Tests/Win11ShellCoreTests/  # Win11ShellCore & KeyboardEngine unit tests
└── scripts/
    ├── build-app.sh                # Builds signed build/FileExplorer.app
    ├── build-win11shell.sh         # Builds signed build/Win11Shell.app
    ├── up.sh                       # Delegates to ../up
    └── down.sh                     # Delegates to ../down
```

---

## Requirements & Build / Test

- **macOS 15.0+** (Apple Silicon / Intel)
- **Swift 6.0+** / **Xcode 16+**
- **Zero external dependencies** (no Homebrew packages or third-party tools required)

```bash
# Test Win11ShellCore & KeyboardEngine, then build Win11Shell.app
cd Win11Shell && swift test && cd ..
./scripts/build-win11shell.sh
./build/Win11Shell.app/Contents/MacOS/Win11ShellApp --smoke-test

# Test Explorer file operations and window controls, then build FileExplorer.app
swift test
./scripts/build-app.sh
./build/FileExplorer.app/Contents/MacOS/FileExplorerApp --smoke-test

# Render 11 offscreen scenarios with temporary fixtures, including 11_drive_dark.png
./build/FileExplorer.app/Contents/MacOS/FileExplorerApp --snapshot-dir build/snapshots
```
