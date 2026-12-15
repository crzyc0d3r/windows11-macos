import Testing
@testable import Win11ShellCore

@Suite("Actionable status items")
struct TrayItemPresentationTests {
    private func item(
        bundle: String = "com.apple.controlcenter", owner: String = "Control Center",
        identifier: String? = nil, labels: [String] = [], role: String? = "AXMenuBarItem",
        enabled: Bool? = true, actions: [String] = ["AXPress"], primary: Bool = false
    ) -> TrayItemPresentation? {
        TrayItemPresentation(
            bundleID: bundle, appName: owner, identifier: identifier, labels: labels,
            role: role, enabled: enabled, actions: actions, isPrimaryMenu: primary
        )
    }

    @Test("An agent icon and the host's name cannot identify a control")
    func blankButtons() {
        for i in 0..<6 {
            #expect(item(identifier: "com.apple.controlcenter.unknown.\(i)", labels: ["  ", "menu extra"]) == nil)
        }
        #expect(item(bundle: "com.apple.systemuiserver", owner: "SystemUIServer") == nil)
        #expect(item(labels: ["Control Center"], role: nil) == nil)
        #expect(item(labels: ["Control Center"], role: "AXGroup") == nil)
        #expect(item(labels: ["Control Center"], enabled: false) == nil)
        #expect(item(labels: ["Control Center"], actions: []) == nil)
        #expect(item(labels: ["Control Center"], actions: ["AXRaise"]) == nil)
    }

    @Test("Primary app menus never masquerade as tray actions")
    func mainMenu() {
        for title in ["Apple", "Edit", "Help", "Control Center", "File", "Window"] {
            #expect(item(labels: [title], primary: true) == nil)
        }
        let center = item(identifier: "com.apple.menuextra.controlcenter", primary: true)
        #expect(center?.systemSymbol == "switch.2")
        #expect(center?.title == "Control Center")
        #expect(center?.showsInline(hasAppIcon: false) == true)
    }

    @Test("Each system control has its own action without duplicating existing taskbar buttons")
    func systemControls() throws {
        for identifier in ["wifi", "battery", "volume", "sound", "spotlight"] {
            let control = try #require(item(identifier: "com.apple.menuextra.\(identifier)"))
            #expect(control.systemSymbol != nil)
            #expect(!control.showsInline(hasAppIcon: false))
        }
        let control = try #require(item(identifier: "com.apple.controlcenter.bluetooth", actions: ["AXShowMenu"]))
        #expect(control.action == "AXShowMenu")
        #expect(control.showsInline(hasAppIcon: false))
        #expect(control.systemSymbol != item(labels: ["Control Center"])?.systemSymbol)
        #expect(item(labels: ["Wi-Fi"])?.systemSymbol == "wifi")
        #expect(item(labels: ["Wi-Fi, connected"])?.systemSymbol == "wifi")
        let unknown = try #require(item(labels: ["New system feature"]))
        #expect(unknown.systemSymbol == nil)
        #expect(!unknown.showsInline(hasAppIcon: false))
        #expect(!unknown.showsInline(hasAppIcon: true))
    }

    @Test("Unlabeled third-party extras may use a known owner and a genuine app icon")
    func appControls() throws {
        let app = try #require(item(bundle: "org.example.sync", owner: "Sync App", actions: ["AXShowMenu", "AXPress"]))
        #expect(app.title == "Sync App")
        #expect(app.action == "AXPress")
        #expect(app.showsInline(hasAppIcon: true))
        #expect(!app.showsInline(hasAppIcon: false))
        #expect(item(bundle: "org.example.sync", owner: "") == nil)
        #expect(item(bundle: "org.example.sync", owner: "", labels: ["Clock"])?.systemSymbol == nil)
    }
}
