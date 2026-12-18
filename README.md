# Windows 11 for macOS

This Swift 6 project gives macOS a Windows 11-style desktop. `Win11Shell.app`
provides the taskbar, Start menu and keyboard shortcuts. `FileExplorer.app`
provides the file browser. Both apps share window layout code and use SwiftUI,
AppKit and native macOS APIs such as IOKit, `CGEventTap` and `AXUIElement`.
Neither app requires third-party packages or kernel extensions.

[![Start menu with pinned Mac apps and recommended files above the centered Windows-style taskbar](docs/screenshots/start-menu.png)](docs/screenshots/start-menu.png)

[Screenshots](#screenshots) · [Remote files over Tailscale](#remote-files-over-tailscale) · [Keyboard shortcuts](#global-windows-11-shortcuts)

You need macOS 15 or newer and Xcode 16 or newer. The scripts work with
System Integrity Protection enabled. Before installing, run `./up --dry-run`
to review the planned changes to apps, system settings and keyboard mapping.

---

## Quick Start (`./up` & `./down`)

```bash
# Save the current settings and enable the shell
./up
```

To restore your saved settings later, run the following command.

```bash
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

On first run, `./up` saves a one-time backup in `~/Library/Application Support/HackedpleWin11/backup/`. It includes the Dock and Finder preferences and the global `_HIHideMenuBar` and `NSFileViewer` settings.

When you quit Win11Shell or run `./down`, the shell removes its Option and Command swap from the built-in keyboard and connected Apple keyboards. Running `./down` also restores the saved preferences and removes the LaunchAgent, shell log and backup directory.

### macOS Permissions Checklist

After running `./up` the first time, `./up` prints `--check-permissions` status. Grant these permissions to **Win11 Shell** in **System Settings → Privacy & Security** so global shortcuts, window management, and live thumbnails work everywhere:
1. **Accessibility**: Enable `Win11 Shell` (required for per-window menu bars, window snapping, and right-side caption controls)
2. **Input Monitoring**: Enable `Win11 Shell` (required for native `CGEventTap` Windows 11 shortcuts, solo `Win` key Start Menu tap, and the custom `Alt+Tab` switcher)
3. **Screen & System Audio Recording** enables color matching for window buttons, the temporary desktop cover, and live taskbar and `Alt+Tab` previews.

The local build script signs each release ad hoc. After a rebuild, macOS may ask for the same permissions again.

---

## Screenshots

These screenshots use a sample profile, files and devices. Select any image to open it at full size.

### File Explorer

Drag a tab to an edge of the file list to split a pane. Here, a second split
keeps the folder grid on the left and stacks a file list above photos on the right.

[![Three docked Explorer panes showing Studio Drive, Workspace and Photos](docs/screenshots/explorer-splits.png)](docs/screenshots/explorer-splits.png)

| Large icons | Preview pane |
|:---:|:---:|
| [![Studio Drive folders and files in dark mode](docs/screenshots/explorer-icons.png)](docs/screenshots/explorer-icons.png) | [![A sunset image selected in the photo grid and enlarged in the Preview pane](docs/screenshots/explorer-preview.png)](docs/screenshots/explorer-preview.png) |
| **Docker container** | **Tailscale devices** |
| [![Files inside a Docker container with README.md selected and container details visible](docs/screenshots/explorer-docker.png)](docs/screenshots/explorer-docker.png) | [![Tailscale computers with online status and an option to browse shared folders](docs/screenshots/explorer-tailscale.png)](docs/screenshots/explorer-tailscale.png) |

### Taskbar and window switching

| System & Widgets | Quick Settings · `Win+A` | Taskbar settings |
|:---:|:---:|:---:|
| [![CPU, memory, battery and network status](docs/screenshots/widgets.png)](docs/screenshots/widgets.png) | [![Wi-Fi, Bluetooth, appearance, display brightness and volume controls](docs/screenshots/quick-settings.png)](docs/screenshots/quick-settings.png) | [![Taskbar alignment, auto-hide and window menu options](docs/screenshots/taskbar-settings.png)](docs/screenshots/taskbar-settings.png) |

Use `Alt+Tab` to switch between individual windows, including multiple windows of the same app.

[![Window switcher with Photos highlighted among four File Explorer windows](docs/screenshots/window-switcher.png)](docs/screenshots/window-switcher.png)

### Snipping Tool

| Rectangle capture · `Win+Shift+S` | Capture editor |
|:---:|:---:|
| [![A rectangular selection around five Gallery thumbnails with its pixel dimensions](docs/screenshots/snip-selection.png)](docs/screenshots/snip-selection.png) | [![A Gallery screenshot in the editor with drawing, cropping, text and save controls](docs/screenshots/snip-editor.png)](docs/screenshots/snip-editor.png) |

---

## Shell Architecture & Features

![Windows 11 for macOS workflow from Native macOS desktop to Restore saved macOS settings](docs/architecture.svg)

### 1. Windows 11 Taskbar & System Tray (`Win11Shell.app`)
A full-width **48pt Acrylic/Mica taskbar** rendered per display (replaces Apple's hidden Dock, supports fullscreen auto-hide and optional taskbar auto-hide):
- **Center or Left Alignment**: Start button, Search (`Win+S`), Task View (`Win+Tab`), and pinned/running app icons (`FileExplorer` pinned first; Finder hidden).
- **Taskbar Interactions**: Active accent pill, left-click active app to minimize/hide, middle-click to open a new window, **live hover window previews** with per-window close (`✕`), and right-click Jump Lists (New Window, open windows, Pin/Unpin, Quit).
- **Widgets & System Stats Chip**: Live CPU load and memory usage badge opening a System & Widgets flyout.
- **System tray** shows named macOS and app controls with a usable Accessibility action. Click an icon to invoke the native action. The `^` list includes controls without a distinct icon and controls that do not fit. Wi-Fi, sound and battery share the Quick Settings button.
- **Quick Settings Flyout (`Win+A`)**: Interactive Wi-Fi toggle/SSID, Bluetooth status, Dark/Light mode, Hide Top Menu Bar, Auto-Hide Taskbar, Per-Window Menu Bar toggle, Display Brightness slider, Volume slider + mute, Battery status, and live Accessibility / Input Monitoring permission status.
- **Brightness** follows the taskbar that opened Quick Settings. Displays with writable backlights use hardware brightness. Other monitors use a click-through software dimmer from 25% to 100%. Set it to 100%, disconnect the display or quit the shell to remove it.
- **Clock & Calendar Flyout (`Win+N`)**: Live clock, date, and interactive month calendar grid.
- **Snipping Tool** starts with `Win+Shift+S`. Choose an area or window and select photo or video. Once recording starts, the timer and Stop button appear in the taskbar. Click Stop or press `Win+Shift+S` again to save. Right-click the timer to discard. Click **Edit capture** after saving or open Snipping Tool from Start to edit the latest capture. Selection, saving and recording leave the foreground app in focus.
- **Show Desktop Sliver (`Win+D`)** & **Taskbar Settings** right-click menu.

### 2. Windows 11 Start Menu (`Win` / Start Button)
- Type immediately after opening Start with the taskbar button, `Win` or `Win+S`. Search ranks prefix matches first. Press `Enter` to launch the selected result.
- 6-column **Pinned** apps grid with Pin/Unpin context actions and **All Apps** alphabetical list
- **Recommended** recent files from `~/Desktop`, `~/Downloads`, and `~/Documents`
- User profile badge and **Power** menu (`Lock`, `Sleep`, `Restart`, `Shut down`, `Sign out`)

### 3. Per-Window Self-Contained Menu Bar, Window Snapping & Right-Side Controls (`— □ ✕`)
`Win11Shell` uses a **34-point bar** with right-side controls and light and dark appearances. If Accessibility identifies a plain native title and a clear content boundary, the shell places its controls over that title. It reserves a separate row for tabs, toolbars and windows with uncertain layouts. File Explorer draws its own controls in the tab row.
- **App menus** follow the focused window's enabled macOS menus. Extra menus collapse into `•••`. Confirmation dialogs and sheets omit the app menus and maximize controls.
- **Closing and overlapping windows** use the process and window numbers from Window Server to match controls to visible windows. Pressing Close removes the caption and native button cover together. The shell checks again if the app cancels the close.
- **Native button covers** match the visible toolbar around each button row. The shell samples the same row on either side of the buttons to avoid picking up a light toolbar underneath a dark title. It uses the caption color until a reliable sample is available.
- **Custom Window Snapper (`WindowSnapManager`)** supports `Win+Arrow` and drag-to-edge snapping. A thin outline behind the window previews the target without blurring the desktop. Releasing at the edge applies the snap. The shell saves each window’s restore frame and fits visible windows into the Windows 11 work area at startup.
- **Moving windows** uses the replacement title bar. The shell blocks movement from the original title while passing through native tabs, fields and toolbar buttons. With Screen Recording access, hovering over the draggable area prepares a short-lived image of the window and its controls and the desktop immediately behind it. These images stay in memory. During a drag the document and controls move as a single still image. The app receives its new position on release. When the window starts partly off-screen, the shell captures its document and controls separately and combines them before moving. If capture is unavailable or too slow, the shell moves the live window and follows its confirmed position. It pauses taskbar previews and periodic system checks during the drag. Pulling a maximized window down restores it under the same point on the bar. Double-click to maximize or restore a supported window.
- **Resizing** starts on the outer frame. The top handles and their cursors stop at the bottom of the shell caption. A thin outline follows the pointer. The shell applies the new size on release and anchors the opposite corner.
- **Right-side caption buttons** follow the actions available on each window.
  - `—` Minimize window
  - `□` / `❐` Maximize/Restore for windows with native Zoom and room to grow in both dimensions, with a **Windows 11 Snap Layouts** hover picker (`50/50`, `66/34`, quadrants)
  - `✕` Close window / **quit app on last window** (keeping background tray apps like Outlook, Teams, WhatsApp, OneDrive, and Tailscale alive)

### 4. macOS Dock, Top Menu Bar & Finder Suppression
- Hides Apple's native Dock (`autohide=true`, `autohide-delay=1000`, `autohide-time-modifier=0`, `no-bouncing=true`).
- Explorer and floating windows reserve the upper 34 points or the larger system inset. Maximizing a covered app on a flat display puts the shell controls in this space, flush with the top. Displays with a camera housing retain their safe area. A full-screen app can still use the whole display.
- The pointer guard corrects an upward approach once. Sideways or downward motion cancels pending menu dismissal, and a shared edge stays open for crossing displays. A stationary pointer can be moved below a confirmed menu reveal once. On external screens the shell shows a verified desktop sample only while the native menu is visible.
- Explorer requests a hidden menu while the shell runs. It temporarily switches to auto-hide during minimization and until the last minimized Explorer window returns or closes, so the Dock can perform the minimize operation.
- Sets `FileExplorer.app` (`com.hackedple.fileexplorer`) as the default folder handler (`NSFileViewer`), disables Finder desktop (`CreateDesktop=false`), enables `QuitMenuItem`, and intercepts Finder activations at runtime to redirect straight to `FileExplorer.app`.

### 5. Windows 11 File Explorer (`FileExplorer.app`)
- **Home** has a **Filter** menu for Word, Excel, PowerPoint, images, PDFs and videos. Filtering affects Favorites and Recent, keeps Quick access visible and resets when you leave Home. Choose **All file types** to clear it. Drag from empty space across any of the three sections to select items. Shrinking the rectangle removes items from the selection. The same file in Favorites and Recent counts once. **… → Options** opens Folder Options & Appearance on Home and in folders.
- **This PC** supports single-click selection for folders, drives, cloud locations and Network. Use Shift to select a range, Command to toggle a tile, and Return or a double-click to open it. Click empty space to clear selection. The single-click-to-open preference is honored.
- **This PC → Docker** lists running local containers as drives. Create files and folders with **New**, double-click a text file to edit and save with `Ctrl+S`, or right-click to rename, move, copy or delete an item. Use Cut, Copy and Paste within a drive. Drag, paste or **Import** local files and folders into a container. **Copy to Mac** exports a file or folder. Transfers stop if the destination name is already in use.
- **Docker writes** use the container’s configured user. Changes inside writable bind mounts and volumes affect the underlying files. Deletion requires confirmation and bypasses Trash. The editor supports UTF-8 files up to 4 MiB and checks for changes before saving. Browsing requires `/bin/sh`, writes require common Unix file utilities, and folder imports require `tar` in the container. Explorer uses the existing local Docker CLI and socket and does not start Docker or containers.
- **[Tailscale](#remote-files-over-tailscale)** lists machines by name, IP address and operating system. Choose **Remote files…** for the Explorer helper or **Browse shares…** for SMB shares.
- **Window controls** share the 40-point tab row. Drag the free space to move the window, double-click to maximize or restore, or hover over maximize to select a Snap Layout. Tabs support drag-and-drop reordering and moving to a new window.
- **Docking tabs and windows** lets you split any pane repeatedly. To split a pane that has only one tab, first open another with **+**. Drag a tab label into the file list, towards its top, bottom, left or right edge. Release when the preview highlights the half you want. Repeat within any resulting pane. You can also move a tab from another pane or window. To dock an entire window with all its tabs and splits, drag the empty part of its title bar to a pane edge in another Explorer window. Drag a divider to resize the panes.
- **Managing panes** works from each pane’s tab strip. Right-click a tab to choose a split direction, or drop it in another pane’s center or tab strip to join that group. Closing the last tab in a pane removes its divider. **Merge tabs** puts all groups back on one strip. The address bar, commands and inspector follow the focused pane. Restoring a saved session reopens all tabs on one strip.
- **Dragging** moves Explorer with the pointer. A snap preview appears behind the window only at a screen edge. Releasing at the upper edge maximizes Explorer without starting a native desktop drag. Launching Explorer with `--restore-session` reopens the saved tabs once and keeps the normal startup preference.
- **Navigation** uses a 48-point address row with breadcrumbs, an editable path and scoped search. The sidebar shows pinned folders and mounted drives. Use Up at a drive root to return to **This PC**.
- **View** offers Extra large, Large, Medium and Small icons, List, Details, Tiles and Content. **Small icons** arranges items in rows across the window. **List** fills columns from top to bottom. Choose **View → Details pane** (`Alt+Shift+P`) for file information or **View → Preview pane** (`Alt+P`) for previews. **View → Show** controls the navigation pane, compact spacing, item check boxes, file name extensions and hidden items.
- **Destinations** include Home, This PC, Gallery, Network and Trash. Drive names come from macOS.
- **Compress to** appears in the right-click and **…** menus. Select files or folders and choose ZIP, 7z or TAR. **Additional options…** lets you set the name, destination, format, method and compression level where supported. Explorer uses the built-in macOS `ditto` and `tar` tools. Choose **Extract all** to unpack an archive.
- **File operations** include live `DispatchSource` watching, asynchronous copy and move, Undo/Redo and bidirectional `NSPasteboard` cut/copy/paste.

---

## Remote files over Tailscale

Open **Tailscale** in the File Explorer sidebar and select an online machine. Explorer reads the local Tailscale device list and waits for you to choose a connection.

| What you want to open | How to connect |
|---|---|
| Linux files | Choose **Remote files…**, enter the Linux SSH user and port, then click **Connect**. Select the host under **File systems**. |
| A WSL 2 distribution | Select the **Windows** machine. Use the Linux account and the port forwarded to that distribution. Explorer suggests `2222`. |
| A running Docker container | Connect to its Linux host and choose the container under **File systems**. The host helper needs access to the configured Docker socket. |
| A Proxmox or KVM/libvirt guest | Connect to the host, choose a VM or container under **Guests**, then select its Tailscale machine. Each guest needs its own helper and SSH login. |
| An existing SMB share | Choose **Browse shares…**. macOS handles sign-in and opens the selected shares in Explorer tabs. No helper is required. |

### Set up the Explorer helper

1. Follow the [Linux and WSL 2 setup guide](docs/remote-files.md) to install the helper as an OpenSSH subsystem. The desktop installer leaves remote machines untouched.
2. Choose the folder to expose. Use `-root /` for the whole filesystem accessible to the SSH account. Verify the server’s host key on your Mac before connecting.
3. Start with read-only access. Choose **Download…** to copy files or folders to your Mac. Use **Open as text** to read UTF-8 files up to 4 MiB.
4. To allow changes, add `-write` to the subsystem configuration, reload OpenSSH and reconnect. Use **New**, **Upload…**, **Save** and **Manage** to create, upload, edit, rename, copy, move or delete items.

**Remote deletes are permanent.** Changes to files on a container’s writable bind mounts also affect the host. See the [Docker and guest setup instructions](docs/remote-files.md#optional-docker-and-linux-guest-access) before enabling these options.

---

## Native Keyboard Engine & Window Switching

### Modifier layout

| Apple keyboard | PC keyboard | Example |
|---|---|---|
| Control | Ctrl | Press `Control+A` to select all text in the focused field. |
| Option | Windows | Tap Option to open Start or press `Option+E` to open Explorer. |
| Command | Alt | Hold Command and tap Tab to cycle through windows. Add Shift to cycle backward. Release Command to switch. |

Win11Shell applies this layout to the built-in keyboard and external Apple keyboards
when its keyboard handler starts, when a keyboard connects and after wake.
PC keyboards keep their existing layout. A conflicting custom Option or Command
mapping takes precedence.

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
| `Win+Shift+S` | Start a snip or stop and save a screen recording |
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
├── remote/                         # Optional Linux and WSL 2 OpenSSH helper
├── Sources/FileExplorer*           # Windows 11 File Explorer app modules
├── Tests/FileExplorerCoreTests/    # FileExplorer unit tests
├── Win11Shell/
│   ├── Package.swift               # Win11Shell Swift 6 package
│   ├── Sources/Win11ShellCore/     # Config, HID mapping, keyboard remapper, geometry, close policy, app catalog
│   ├── Sources/Win11ShellApp/      # Taskbar, Start Menu, Quick Settings, Calendar, Alt+Tab, Snap Manager, Per-Window Bar, Bridges
│   └── Tests/Win11ShellCoreTests/  # Win11ShellCore & KeyboardEngine unit tests
└── scripts/
    ├── build-app.sh                # Builds signed build/FileExplorer.app
    ├── build-remote.sh             # Tests and cross-compiles the optional Linux helper
    ├── build-win11shell.sh         # Builds signed build/Win11Shell.app
    ├── up.sh                       # Delegates to ../up
    └── down.sh                     # Delegates to ../down
```

---

## Requirements & Build / Test

- **macOS 15.0+** (Apple Silicon / Intel)
- **Swift 6.0+** / **Xcode 16+**
- The desktop apps build with the macOS SDK alone. Building the optional remote helper requires **Go 1.25+**.

```bash
# Test Win11ShellCore & KeyboardEngine, then build Win11Shell.app
cd Win11Shell && swift test && cd ..
./scripts/build-win11shell.sh
./build/Win11Shell.app/Contents/MacOS/Win11ShellApp --smoke-test

# Test Explorer file operations and window controls, then build FileExplorer.app
swift test
./scripts/build-app.sh
./build/FileExplorer.app/Contents/MacOS/FileExplorerApp --smoke-test

# Render 21 offscreen scenarios with temporary fixtures, including Tailscale and Docker
./build/FileExplorer.app/Contents/MacOS/FileExplorerApp --snapshot-dir build/snapshots
```

Docker and Tailscale are optional integrations. The default tests use local fixtures. Set `FILE_EXPLORER_TEST_DOCKER=1` or `FILE_EXPLORER_TEST_TAILSCALE=1` to include live discovery. The separate Docker write test runs only when `FILE_EXPLORER_DOCKER_FIXTURE_ID` is the full ID of a disposable test container named with the prefix `explorer-rw-test-`. It uses a unique folder under `/tmp` inside that container.

With Go 1.25 or later, run the remote file transfer tests against a temporary local folder without connecting to any machines.

```sh
./scripts/build-remote.sh
FILE_EXPLORER_TEST_REMOTE_HELPER="$PWD/build/remote/explorer-files" swift test --filter Remote
```
