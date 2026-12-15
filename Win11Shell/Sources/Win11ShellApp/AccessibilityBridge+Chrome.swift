import ApplicationServices
import Foundation
import Win11ShellCore

@MainActor
extension AccessibilityBridge {
    struct WindowChrome {
        let capabilities: WindowChromeCapabilities
        let mask: TrafficLightMask?
        let closeButton: AXUIElement?
    }

    // Read the actions and geometry together so the cover and the caption describe the same window.
    static func windowChrome(for element: AXUIElement, isFileExplorer: Bool = false) -> WindowChrome? {
        let buttonNames = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, kAXFullScreenButtonAttribute]
        let sizeNames = ["AXMinSize", "AXMinimumSize"]
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXModalAttribute, kAXChildrenAttribute,
                     kAXPositionAttribute, kAXSizeAttribute] + buttonNames + sizeNames
        let values = chromeAttributes(of: element, names: names)
        guard let role = values[kAXRoleAttribute] as? String else { return nil }
        var minimumSize = CGSize.zero
        for name in sizeNames {
            guard let value = values[name], CFGetTypeID(value) == AXValueGetTypeID() else { continue }
            var size = CGSize.zero
            if AXValueGetValue(value as! AXValue, .cgSize, &size),
               size.width.isFinite, size.height.isFinite, size.width > 0 || size.height > 0 {
                minimumSize = size
                break
            }
        }
        var buttons: [String: AXUIElement] = [:]
        for name in buttonNames {
            if let ref = values[name], CFGetTypeID(ref) == AXUIElementGetTypeID() {
                buttons[name] = (ref as! AXUIElement)
            }
        }

        // Some apps keep focus on the parent while the sheet owns the actions.
        // Others expose their window buttons only as direct AX children.
        var hasSheet = false
        let children = values[kAXChildrenAttribute] as? [AXUIElement] ?? []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        for child in children.prefix(24) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            AXUIElementSetMessagingTimeout(child, 0.05)
            let info = chromeAttributes(of: child, names: [kAXRoleAttribute, kAXSubroleAttribute])
            if info.isEmpty { break }
            let role = info[kAXRoleAttribute] as? String
            if role == kAXSheetRole {
                hasSheet = true
                if buttons.count >= 3 { break }
            }
            if role == kAXButtonRole, let subrole = info[kAXSubroleAttribute] as? String,
               buttonNames.contains(subrole), buttons[subrole] == nil {
                buttons[subrole] = child
            }
        }

        var enabled: [String: Bool] = [:]
        var frames: [CGRect] = []
        for (name, button) in buttons {
            AXUIElementSetMessagingTimeout(button, 0.05)
            let attributes = chromeAttributes(of: button, names: [kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute])
            if let frame = chromeRect(attributes) { frames.append(frame) }
            if let available = attributes[kAXEnabledAttribute] as? Bool {
                enabled[name] = available
            } else {
                var actions: CFArray?
                enabled[name] = AXUIElementCopyActionNames(button, &actions) == .success
                    && (actions as? [String])?.contains(kAXPressAction) == true
            }
        }

        var settable: DarwinBoolean = false
        let sizeResult = AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable)
        let capabilities = WindowChromeCapabilities(
            role: role,
            subrole: values[kAXSubroleAttribute] as? String,
            isModal: values[kAXModalAttribute] as? Bool == true,
            hasAttachedSheet: hasSheet,
            closeEnabled: enabled[kAXCloseButtonAttribute],
            minimizeEnabled: enabled[kAXMinimizeButtonAttribute],
            zoomEnabled: enabled[kAXZoomButtonAttribute],
            fullScreenEnabled: enabled[kAXFullScreenButtonAttribute],
            isResizable: sizeResult == .success ? settable.boolValue : nil,
            isFileExplorer: isFileExplorer,
            nativeMinimumSize: minimumSize
        )
        let mask = chromeRect(values).flatMap { TrafficLightMask(windowAXFrame: $0, buttonAXFrames: frames) }
        return WindowChrome(capabilities: capabilities, mask: mask, closeButton: buttons[kAXCloseButtonAttribute])
    }

    private static func chromeRect(_ values: [String: AnyObject]) -> CGRect? {
        var position = CGPoint.zero
        var size = CGSize.zero
        guard let pos = values[kAXPositionAttribute], CFGetTypeID(pos) == AXValueGetTypeID(),
              let dimensions = values[kAXSizeAttribute], CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &position),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func chromeAttributes(of element: AXUIElement, names: [String]) -> [String: AnyObject] {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
        if result == .success, let values = values as? [AnyObject] {
            return Dictionary(uniqueKeysWithValues: zip(names, values))
        }
        // Some accessibility implementations reject the whole batch when an
        // optional attribute is unknown. Never fan out a messaging timeout.
        guard result == .attributeUnsupported || result == .notImplemented || result == .illegalArgument else { return [:] }
        var individual: [String: AnyObject] = [:]
        for name in names {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            if status == .cannotComplete || status == .invalidUIElement { break }
            if status == .success { individual[name] = value }
        }
        return individual
    }
}
