import Foundation

/// A menu bar can contain spacers, groups, and even an application's main menus.
/// Only controls with a usable name and an action belong in the system tray.
public struct TrayItemPresentation: Sendable {
    public let title: String
    public let systemSymbol: String?
    public let action: String
    public let allowsAppIcon: Bool

    public init?(
        bundleID: String, appName: String, identifier: String?, labels: [String],
        role: String?, enabled: Bool?, actions: [String], isPrimaryMenu: Bool
    ) {
        guard let role, ["AXMenuBarItem", "AXMenuButton", "AXButton", "AXPopUpButton"].contains(role),
              enabled != false, let action = ["AXPress", "AXShowMenu"].first(where: actions.contains)
        else { return nil }

        let host = bundleID.lowercased()
        let system = host.hasPrefix("com.apple.")
        let names = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty && !["menu extra", "menu bar item", "status item", "button", "item"].contains($0.lowercased())
                && $0 != bundleID && $0 != identifier
        }
        let id = identifier?.lowercased() ?? ""
        // The primary menu can contain Apple, File and Edit, even on system agents.
        // Require the native extra identifier before considering any of its children.
        guard !isPrimaryMenu || (system && id.hasPrefix("com.apple.menuextra.")) else { return nil }
        let control = system ? Self.control(identifier: id, labels: names) : nil
        let owner = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = !system && !owner.isEmpty && owner != bundleID ? owner : nil
        guard let name = names.first ?? control?.name ?? fallback else { return nil }
        self.title = name
        self.systemSymbol = control?.symbol
        self.action = action
        self.allowsAppIcon = !system && !host.isEmpty
    }

    /// Spotlight has a reserved slot. The other three icons already appear in Quick Settings.
    public func showsInline(hasAppIcon: Bool) -> Bool {
        guard let systemSymbol else { return allowsAppIcon && hasAppIcon }
        return !["magnifyingglass", "wifi", "speaker.wave.2", "battery.100"].contains(systemSymbol)
    }

    private static func control(identifier: String, labels: [String]) -> (name: String, symbol: String)? {
        // Match the control itself. A host prefix like com.apple.controlcenter applies
        // to many different items and is never enough to pick an icon.
        let key = identifier.split(separator: ".").last.map(String.init) ?? ""
        for value in [key] + labels {
            // AX descriptions often append a changing state, e.g. "Wi-Fi, connected".
            let words = value.prefix { $0 != "," && $0 != ":" }.lowercased().filter(\.isLetter)
            switch words {
            case "wifi": return ("Wi-Fi", "wifi")
            case "battery": return ("Battery", "battery.100")
            case "bluetooth": return ("Bluetooth", "dot.radiowaves.left.and.right")
            case "sound", "volume": return ("Volume", "speaker.wave.2")
            case "focus", "donotdisturb": return ("Focus", "moon.fill")
            case "spotlight", "spotlightsearch": return ("Spotlight", "magnifyingglass")
            case "clock", "notificationcenter": return ("Notification Center", "bell")
            case "nowplaying": return ("Now Playing", "play.circle")
            case "screenmirroring", "screensharing", "airplay": return ("Screen Mirroring", "rectangle.on.rectangle")
            case "screenrecording": return ("Screen Recording", "record.circle")
            case "displays", "display": return ("Displays", "display")
            case "keyboard": return ("Keyboard", "keyboard")
            case "inputsource", "inputmenu", "textinput": return ("Input Source", "globe")
            case "timemachine": return ("Time Machine", "clock.arrow.circlepath")
            case "accessibility": return ("Accessibility", "accessibility")
            case "fastuser", "fastuserswitching": return ("Switch User", "person.crop.circle")
            case "siri": return ("Siri", "waveform.circle")
            case "vpn": return ("VPN", "lock.shield")
            case "controlcenter", "controlcentre": return ("Control Center", "switch.2")
            default: continue
            }
        }
        return nil
    }
}
