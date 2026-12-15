import AppKit
import ApplicationServices
import Win11ShellCore

public struct TrayExtraItem: @unchecked Sendable, Identifiable {
    public let id: String
    public let pid: pid_t
    public let appName: String
    public let bundleID: String
    fileprivate let presentation: TrayItemPresentation
    public var title: String { presentation.title }
    public var systemSymbol: String? { presentation.systemSymbol }
    public var showsInline: Bool {
        !ambiguousSymbol && presentation.showsInline(hasAppIcon: icon != nil)
    }
    public var label: String {
        guard !bundleID.lowercased().hasPrefix("com.apple."), !appName.isEmpty, title != appName
        else { return title }
        return "\(appName) — \(title)"
    }
    public fileprivate(set) var icon: NSImage?
    fileprivate var ambiguousSymbol = false
    fileprivate let element: AXUIElement
    fileprivate let identifier: String?
    fileprivate let x: CGFloat?
}

extension AccessibilityBridge {
    static func readTrayExtras() async -> [TrayExtraItem] {
        guard hasAccessibilityPermission(prompt: false) else { return [] }
        let hosts = NSWorkspace.shared.runningApplications.compactMap { app -> TrayHost? in
            let pid = app.processIdentifier
            guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, !app.isTerminated else { return nil }
            return TrayHost(pid: pid, name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "")
        }
        // AX requests to a slow or hung app must not block the shell's mouse event tap.
        let extras = await Task.detached(priority: .utility) {
            hosts.flatMap { $0.items() }.sorted {
                let lhs = $0.x ?? .infinity, rhs = $1.x ?? .infinity
                return lhs == rhs ? $0.id < $1.id : lhs < rhs
            }
        }.value
        // A process icon cannot distinguish multiple controls from the same host.
        // Keep those controls by name in overflow instead of repeating the icon.
        var seen = Set<String>()
        let distinct = extras.filter { seen.insert("\($0.bundleID):\($0.label)").inserted }
        let byHost = Dictionary(grouping: distinct, by: \.bundleID)
        let bySymbol = Dictionary(grouping: distinct.compactMap(\.systemSymbol), by: { $0 })
        return distinct.compactMap { extra in
            guard let app = NSRunningApplication(processIdentifier: extra.pid), !app.isTerminated else { return nil }
            var item = extra
            if let symbol = extra.systemSymbol {
                item.ambiguousSymbol = bySymbol[symbol]?.count != 1
            }
            // System agents commonly return the generic white application icon.
            // For third-party apps only use a declared bundle icon.
            if extra.presentation.allowsAppIcon, byHost[extra.bundleID]?.count == 1,
               let url = app.bundleURL, let bundle = Bundle(url: url),
               ["CFBundleIconName", "CFBundleIconFile"].contains(where: {
                   !((bundle.object(forInfoDictionaryKey: $0) as? String) ?? "").isEmpty
               }), let icon = app.icon, icon.isValid {
                item.icon = icon
            }
            return item
        }
    }

    static func activateTrayExtra(_ item: TrayExtraItem) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            func press(_ target: TrayExtraItem) -> AXError {
                AXUIElementPerformAction(target.element, target.presentation.action as CFString)
            }
            let result = press(item)
            // A menu tracking loop may itself time out. Only retry a demonstrably stale element.
            guard result == .invalidUIElement, item.identifier != nil else { return result == .success }
            let host = TrayHost(pid: item.pid, name: item.appName, bundleID: item.bundleID)
            let matches = host.items().filter { $0.identifier == item.identifier }
            guard matches.count == 1, let current = matches.first, current.id == item.id else { return false }
            return press(current) == .success
        }.value
    }
}

private struct TrayHost: Sendable {
    let pid: pid_t
    let name: String
    let bundleID: String

    func items() -> [TrayExtraItem] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        func children(of attribute: String) -> [AXUIElement] {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, attribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return [] }
            let bar = ref as! AXUIElement
            AXUIElementSetMessagingTimeout(bar, 0.08)
            var children: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &children) == .success,
                  let elements = children as? [AXUIElement] else { return [] }
            return elements
        }
        let extras = children(of: kAXExtrasMenuBarAttribute)
        // These menu-only system agents can expose their extras as the primary
        // bar. Never import an ordinary app's File/Edit menus into the tray.
        let systemHosts = ["com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.spotlight"]
        let primary = extras.isEmpty && systemHosts.contains(bundleID.lowercased())
        let elements = primary ? children(of: kAXMenuBarAttribute) : extras
        guard !elements.isEmpty else { return [] }

        let keys = [kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
                    kAXEnabledAttribute, kAXPositionAttribute, kAXRoleAttribute]
        var items: [TrayExtraItem] = []
        for (index, element) in elements.enumerated() {
            guard !items.contains(where: { CFEqual($0.element, element) }) else { continue }
            AXUIElementSetMessagingTimeout(element, 0.12)
            var values: CFArray?
            let result = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values)
            var attributes: [String: AnyObject] = [:]
            if result == .success, let values = values as? [AnyObject] {
                attributes = Dictionary(uniqueKeysWithValues: zip(keys, values))
            } else if result == .notImplemented || result == .attributeUnsupported || result == .illegalArgument {
                for key in keys {
                    var value: CFTypeRef?
                    let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
                    if status == .cannotComplete || status == .invalidUIElement { break }
                    if status == .success { attributes[key] = value }
                }
            }
            guard !attributes.isEmpty else { continue }
            func text(_ key: String) -> String? {
                guard let value = (attributes[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty else { return nil }
                return value
            }
            let identifier = text(kAXIdentifierAttribute)
            var actions: CFArray?
            guard AXUIElementCopyActionNames(element, &actions) == .success,
                  let actions = actions as? [String],
                  let presentation = TrayItemPresentation(
                    bundleID: bundleID, appName: elements.count == 1 ? name : "", identifier: identifier,
                    labels: [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].compactMap(text),
                    role: text(kAXRoleAttribute), enabled: attributes[kAXEnabledAttribute] as? Bool,
                    actions: actions, isPrimaryMenu: primary
                  ) else { continue }
            var x: CGFloat?
            var point = CGPoint.zero
            if let position = attributes[kAXPositionAttribute], CFGetTypeID(position) == AXValueGetTypeID(),
               AXValueGetValue(position as! AXValue, .cgPoint, &point), point.x.isFinite {
                x = point.x
            }
            // Titles such as the clock and battery percentage change independently of identity.
            // A host can reuse an identifier for several distinct menu extras.
            let repeats = items.filter { $0.identifier == identifier }.count
            let key = identifier.map { "ax:\($0):\(repeats)" } ?? "index:\(index)"
            let id = "\(pid):\(key)"
            items.append(TrayExtraItem(id: id, pid: pid, appName: name, bundleID: bundleID,
                                       presentation: presentation, element: element,
                                       identifier: identifier, x: x))
        }
        return items
    }
}
