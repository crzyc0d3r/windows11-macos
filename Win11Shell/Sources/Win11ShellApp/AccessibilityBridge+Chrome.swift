import AppKit
import ApplicationServices
import Foundation
import Win11ShellCore

@MainActor
extension AccessibilityBridge {
    struct WindowChrome {
        let capabilities: WindowChromeCapabilities
        let geometryIsStable: Bool
        let mask: TrafficLightMask?
        let closeButton: AXUIElement?
        let minimizeButton: AXUIElement?
        let replaceableTitleHeight: CGFloat
    }

    // Read the actions and geometry together so the cover and the caption describe the same window.
    static func windowChrome(
        for element: AXUIElement, isFileExplorer: Bool = false,
        window target: AXWindowInfo? = nil, priorMask: CGRect? = nil
    ) -> WindowChrome? {
        let buttonNames = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, kAXFullScreenButtonAttribute]
        let minimumNames = ["AXMinSize", "AXMinimumSize"]
        let maximumNames = ["AXMaxSize", "AXMaximumSize"]
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXModalAttribute, kAXChildrenAttribute,
                     kAXPositionAttribute, kAXSizeAttribute] + buttonNames + minimumNames
        let values = chromeAttributes(
            of: element, names: names, measuring: [kAXTitleUIElementAttribute] + maximumNames
        )
        guard let role = values[kAXRoleAttribute] as? String else { return nil }
        let minimumSize = chromeSize(in: values, names: minimumNames)
        let maximumSize = chromeSize(in: values, names: maximumNames)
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
        let title = values[kAXTitleUIElementAttribute]
        let measureTitle = !isFileExplorer && role == kAXWindowRole
            && values[kAXSubroleAttribute] as? String == kAXStandardWindowSubrole
            && values[kAXModalAttribute] as? Bool == false
            && title.map { CFGetTypeID($0) == AXUIElementGetTypeID() } == true
            && children.count <= 24
        var measured: [NativeTitlebar.Child] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        for child in children.prefix(24) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            AXUIElementSetMessagingTimeout(child, 0.05)
            let info = chromeAttributes(
                of: child, names: [kAXRoleAttribute, kAXSubroleAttribute],
                measuring: measureTitle ? [kAXPositionAttribute, kAXSizeAttribute] : []
            )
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
            if measureTitle, let title, let role, let frame = chromeRect(info) {
                let isButton = role == kAXButtonRole && buttons.values.contains { CFEqual(child, $0) }
                measured.append((role, frame, CFEqual(child, title), isButton))
            }
        }

        var enabled: [String: Bool] = [:]
        var frames: [CGRect] = []
        for (name, button) in buttons {
            AXUIElementSetMessagingTimeout(button, 0.05)
            let attributes = chromeAttributes(
                of: button, names: [kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute],
                measuring: name == kAXZoomButtonAttribute ? [kAXHiddenAttribute] : []
            )
            let frame = chromeRect(attributes)
            if let frame { frames.append(frame) }
            if name == kAXZoomButtonAttribute,
               attributes[kAXHiddenAttribute] as? Bool == true || frame?.isEmpty == true {
                enabled[name] = false
                continue
            }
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
        var ownerBundleID: String?
        var pid: pid_t = 0
        if let target, !isFileExplorer {
            ownerBundleID = NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier
        } else if enabled[kAXZoomButtonAttribute] == true,
           minimumSize.width <= 0 || maximumSize.width <= 0,
           AXUIElementGetPid(element, &pid) == .success {
            ownerBundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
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
            nativeMinimumSize: minimumSize,
            nativeMaximumSize: maximumSize,
            ownerBundleID: ownerBundleID
        )
        // AX reports absolute button positions in separate calls. A move or
        // resize during those calls can produce a plausible but displaced mask.
        // Preserve the actions even when the geometry needs another scan.
        let window = chromeRect(values).flatMap { initial -> CGRect? in
            let final = chromeAttributes(of: element, names: [kAXPositionAttribute, kAXSizeAttribute])
            return chromeRect(final) == initial ? initial : nil
        }
        var mask = window.flatMap { TrafficLightMask(windowAXFrame: $0, buttonAXFrames: frames) }
        if let target, let window, let row = mask, row.buttonCount == 3,
           ownerBundleID == "com.apple.systempreferences", capabilities.showsAppMenus,
           row.relativeRect != priorMask, target.windowID != kCGNullWindowID {
            mask = row.alignedToSettingsButtons(
                in: window, pid: target.pid, windowID: target.windowID,
                snapshots: settingsButtonWindows(for: target), previous: priorMask
            )
        }
        let height = NativeTitlebar.replaceableHeight(
            window: window, mask: mask, capabilities: capabilities, childCount: children.count, children: measured
        )
        return WindowChrome(capabilities: capabilities, geometryIsStable: window != nil,
                            mask: mask, closeButton: buttons[kAXCloseButtonAttribute],
                            minimizeButton: buttons[kAXMinimizeButtonAttribute],
                            replaceableTitleHeight: height)
    }

    /// The normal window list deliberately excludes small button backings.
    private static func settingsButtonWindows(for target: AXWindowInfo) -> [OnScreenWindowSnapshot] {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenAboveWindow, .optionIncludingWindow, .excludeDesktopElements], target.windowID
        ) as? [[String: Any]] else { return [] }
        return windows.compactMap { item in
            guard item[kCGWindowOwnerPID as String] as? pid_t == target.pid,
                  item[kCGWindowLayer as String] as? Int == 0,
                  let alpha = item[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                  let id = item[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = item[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return OnScreenWindowSnapshot(windowID: id, pid: target.pid, ownerName: "", axBounds: rect)
        }
    }

    private static func chromeSize(in values: [String: AnyObject], names: [String]) -> CGSize {
        for name in names {
            guard let value = values[name], CFGetTypeID(value) == AXValueGetTypeID() else { continue }
            var size = CGSize.zero
            if AXValueGetValue(value as! AXValue, .cgSize, &size),
               size.width.isFinite, size.height.isFinite, size.width > 0 || size.height > 0 {
                return size
            }
        }
        return .zero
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

    private static func chromeAttributes(
        of element: AXUIElement, names: [String], measuring: [String] = []
    ) -> [String: AnyObject] {
        // Extra title geometry is batch-only. A rejected batch must not generate
        // additional cross-process calls to decide whether a title can be covered.
        let batch = names + measuring
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, batch as CFArray, [], &values)
        if result == .success, let values = values as? [AnyObject] {
            return Dictionary(uniqueKeysWithValues: zip(batch, values))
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
