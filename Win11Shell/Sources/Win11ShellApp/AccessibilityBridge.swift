import AppKit
import ApplicationServices
import Foundation
@preconcurrency import ScreenCaptureKit
import Win11ShellCore

// Private AX helper to extract CGWindowID when available
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

public struct AXWindowInfo: @unchecked Sendable {
    public let pid: pid_t
    public let windowID: CGWindowID
    public let title: String
    public let axFrame: CGRect
    public let isMinimized: Bool
    public let isFullScreen: Bool
    public let element: AXUIElement

    func withFrame(_ frame: CGRect) -> AXWindowInfo {
        AXWindowInfo(pid: pid, windowID: windowID, title: title, axFrame: frame,
                     isMinimized: isMinimized, isFullScreen: isFullScreen, element: element)
    }
}

public struct MirroredMenuItem: @unchecked Sendable {
    public let title: String
    public let isEnabled: Bool
    public let isSeparator: Bool
    public let markChar: String?
    public let keyEquivalent: String?
    public let element: AXUIElement
    public let children: [MirroredMenuItem]
}

@MainActor
public enum AccessibilityBridge {
    public static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    public static func hasInputMonitoringPermission() -> Bool {
        CGPreflightListenEventAccess()
    }

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.screens.first?.frame.height ?? 900
    }

    public static func screenContaining(axFrame: CGRect) -> NSScreen? {
        let primaryH = primaryScreenHeight()
        let cocoaRect = WindowChromeGeometry.axRectToCocoa(axFrame, primaryScreenHeight: primaryH)
        let center = CGPoint(x: cocoaRect.midX, y: cocoaRect.midY)
        if let match = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
            return match
        }
        return NSScreen.screens.max { a, b in
            a.frame.intersection(cocoaRect).area < b.frame.intersection(cocoaRect).area
        } ?? NSScreen.main ?? NSScreen.screens.first
    }

    public static func focusedWindow(for pid: pid_t, fallbackToFirstVisible: Bool = true) -> AXWindowInfo? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)

        var focusedRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRef)
        guard err == .success, let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return fallbackToFirstVisible ? standardWindows(for: pid).first { !$0.isMinimized } : nil
        }
        let winEl = focusedRef as! AXUIElement
        return windowInfo(for: winEl, pid: pid)
    }

    public static func standardWindows(for pid: pid_t) -> [AXWindowInfo] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)

        var listRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &listRef)
        guard err == .success, let elements = listRef as? [AXUIElement] else {
            return []
        }

        return elements.compactMap { windowInfo(for: $0, pid: pid, requireStandardRole: true) }
    }

    public static func windowInfo(
        for element: AXUIElement,
        pid: pid_t,
        requireStandardRole: Bool = false
    ) -> AXWindowInfo? {
        AXUIElementSetMessagingTimeout(element, 0.25)

        var subrole: String?
        if requireStandardRole {
            let role = stringAttribute(element, kAXRoleAttribute)
            if role != (kAXWindowRole as String) {
                return nil
            }
            subrole = stringAttribute(element, kAXSubroleAttribute)
            if let subrole,
               subrole != (kAXStandardWindowSubrole as String),
               subrole != (kAXDialogSubrole as String) {
                return nil
            }
        }

        // A minimized window can lose its position while it is in the Dock.
        // Keep its AX element available for taskbar restore in that case.
        let isMinimized = boolAttribute(element, kAXMinimizedAttribute) ?? false
        guard let axRect = rectAttribute(element) ?? (isMinimized ? .zero : nil) else {
            return nil
        }

        if requireStandardRole, subrole == (kAXDialogSubrole as String) {
            guard axRect.width >= 220,
                  axRect.height >= 120,
                  trafficLightRelativeRect(for: element) != nil
            else {
                return nil
            }
        }

        var wid: CGWindowID = 0
        _ = _AXUIElementGetWindow(element, &wid)

        let title = stringAttribute(element, kAXTitleAttribute) ?? ""
        let isFullScreen = boolAttribute(element, "AXFullScreen") ?? false
        if wid == 0, !isMinimized {
            wid = WindowOverlayLifecycle.matchingWindowID(
                pid: pid, axFrame: axRect, snapshots: onScreenNormalWindows()
            ) ?? kCGNullWindowID
        }

        let effectiveFrame: CGRect
        if !isMinimized,
           wid != 0,
           let live = liveWindowBounds(windowID: wid),
           live.width >= 50,
           live.height >= 50 {
            effectiveFrame = live
        } else {
            effectiveFrame = axRect
        }

        return AXWindowInfo(
            pid: pid,
            windowID: wid,
            title: title,
            axFrame: effectiveFrame,
            isMinimized: isMinimized,
            isFullScreen: isFullScreen,
            element: element
        )
    }

    public static func focusWindow(_ info: AXWindowInfo) {
        let appEl = AXUIElementCreateApplication(info.pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        AXUIElementSetAttributeValue(appEl, kAXHiddenAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)

        if let app = NSRunningApplication(processIdentifier: info.pid) {
            if app.isHidden {
                app.unhide()
            } else {
                app.unhide()
            }
            app.activate(options: [.activateAllWindows])
        }
        AXUIElementSetMessagingTimeout(info.element, 0.25)
        AXUIElementSetAttributeValue(info.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(info.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(info.element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    @discardableResult
    public static func setMinimized(_ element: AXUIElement, minimized: Bool) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.25)
        let result = AXUIElementSetAttributeValue(
            element,
            kAXMinimizedAttribute as CFString,
            minimized ? kCFBooleanTrue : kCFBooleanFalse
        )
        if result == .success { return true }
        // Some apps expose an actionable button but no writable AXMinimized.
        // Never retry an ambiguous timeout or press a button to restore.
        guard minimized, result == .attributeUnsupported || result == .notImplemented || result == .illegalArgument,
              let chrome = windowChrome(for: element), chrome.capabilities.allowsMinimize,
              let button = chrome.minimizeButton else { return false }
        return performPress(button)
    }

    public static func setFrame(_ element: AXUIElement, axFrame: CGRect) {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var pos = axFrame.origin
        var size = axFrame.size
        let posVal = AXValueCreate(.cgPoint, &pos)
        let sizeVal = AXValueCreate(.cgSize, &size)
        // Position -> Size -> Position -> Size prevents AppKit/Electron edge-clamping
        // both when shrinking+moving down (e.g. from native Zoom) and when growing+moving up/left.
        if let posVal {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeVal)
        }
    }

    /// Apply size once. Some apps round the request or enforce an unpublished minimum.
    static func applyWindowChange(
        _ win: AXWindowInfo, to frame: CGRect, resizeEdge: WindowChromeGeometry.WindowResizeEdge? = nil
    ) {
        for change in WindowChromeGeometry.frameChanges(from: win.axFrame, to: frame, resizeEdge: resizeEdge) {
            switch change {
            case .position:
                setPosition(win.element, origin: frame.origin)
            case .size:
                var size = frame.size
                if let value = AXValueCreate(.cgSize, &size) {
                    AXUIElementSetMessagingTimeout(win.element, 0.25)
                    AXUIElementSetAttributeValue(win.element, kAXSizeAttribute as CFString, value)
                }
                guard let resizeEdge, win.axFrame.origin != frame.origin,
                      let accepted = rectAttribute(win.element), !accepted.isEmpty,
                      accepted.width.isFinite, accepted.height.isFinite else { continue }

                // When shrinking, this replaces the pending position write.
                // When growing, only correct an anchor that actually shifted.
                let origin = WindowChromeGeometry.anchoredResizeOrigin(
                    from: win.axFrame, acceptedSize: accepted.size, edge: resizeEdge
                )
                if abs(accepted.minX - origin.x) >= 0.5 || abs(accepted.minY - origin.y) >= 0.5 {
                    setPosition(win.element, origin: origin)
                }
                return
            }
        }
    }

    // Called serially off the event tap. Only pulling a maximized window down
    // requests a size change. Let the app decide the size it actually accepts.
    nonisolated static func moveDuringDrag(_ win: AXWindowInfo, target: CGRect, restore: Bool) -> CGRect? {
        if restore {
            var size = target.size
            if let value = AXValueCreate(.cgSize, &size) {
                AXUIElementSetMessagingTimeout(win.element, 0.08)
                AXUIElementSetAttributeValue(win.element, kAXSizeAttribute as CFString, value)
            }
        }
        setPosition(win.element, origin: target.origin, timeout: 0.04)
        return liveWindowBounds(windowID: win.windowID, visibleOwner: win.pid)
    }

    @discardableResult
    nonisolated public static func setPosition(_ element: AXUIElement, origin: CGPoint, timeout: Float = 0.25) -> Bool {
        AXUIElementSetMessagingTimeout(element, timeout)
        var pos = origin
        guard let posVal = AXValueCreate(.cgPoint, &pos) else {
            return false
        }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, posVal) == .success
    }

    @discardableResult
    public static func pressCloseButton(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var closeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &closeRef) == .success,
              let closeRef,
              CFGetTypeID(closeRef) == AXUIElementGetTypeID()
        else {
            return false
        }
        let closeEl = closeRef as! AXUIElement
        AXUIElementSetMessagingTimeout(closeEl, 0.25)
        return AXUIElementPerformAction(closeEl, kAXPressAction as CFString) == .success
    }

    @discardableResult
    public static func performPress(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.25)
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// A failed AX query must never be interpreted as the user closing the last window.
    static func hasNoWindows(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var count = 0
        return AXUIElementGetAttributeValueCount(app, kAXWindowsAttribute as CFString, &count) == .success && count == 0
    }

    // MARK: - Live Menu Bar Mirroring

    public static func readAppMenuBar(pid: pid_t) -> [MirroredMenuItem] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef,
              CFGetTypeID(menuBarRef) == AXUIElementGetTypeID()
        else {
            return []
        }

        let menuBarEl = menuBarRef as! AXUIElement
        let topItems = childElements(of: menuBarEl)
        // Skip index 0 (Apple menu) when its title is "Apple" or empty
        var results: [MirroredMenuItem] = []
        for (idx, itemEl) in topItems.enumerated() {
            let title = stringAttribute(itemEl, kAXTitleAttribute) ?? ""
            if idx == 0 && (title == "Apple" || title.isEmpty) {
                continue
            }
            if title.isEmpty { continue }
            results.append(MirroredMenuItem(
                title: title,
                isEnabled: boolAttribute(itemEl, kAXEnabledAttribute) ?? true,
                isSeparator: false,
                markChar: nil,
                keyEquivalent: nil,
                element: itemEl,
                children: []
            ))
        }
        return results
    }

    public static func readMenuChildren(of menuBarItem: AXUIElement, maxDepth: Int = 2) -> [MirroredMenuItem] {
        guard maxDepth > 0 else { return [] }
        AXUIElementSetMessagingTimeout(menuBarItem, 0.25)
        let children = childElements(of: menuBarItem)
        guard let menuEl = children.first(where: { stringAttribute($0, kAXRoleAttribute) == (kAXMenuRole as String) })
            ?? (stringAttribute(menuBarItem, kAXRoleAttribute) == (kAXMenuRole as String) ? menuBarItem : nil)
        else {
            return []
        }

        let itemElements = childElements(of: menuEl)
        var items: [MirroredMenuItem] = []
        for el in itemElements {
            let title = stringAttribute(el, kAXTitleAttribute) ?? ""
            let role = stringAttribute(el, kAXRoleAttribute) ?? ""
            if role == "AXSeparatorMenuItem" || title.isEmpty {
                items.append(MirroredMenuItem(
                    title: "",
                    isEnabled: false,
                    isSeparator: true,
                    markChar: nil,
                    keyEquivalent: nil,
                    element: el,
                    children: []
                ))
                continue
            }
            let enabled = boolAttribute(el, kAXEnabledAttribute) ?? true
            let mark = stringAttribute(el, kAXMenuItemMarkCharAttribute)
            let cmdChar = stringAttribute(el, kAXMenuItemCmdCharAttribute)
            let subChildren = readMenuChildren(of: el, maxDepth: maxDepth - 1)
            items.append(MirroredMenuItem(
                title: title,
                isEnabled: enabled,
                isSeparator: false,
                markChar: mark,
                keyEquivalent: cmdChar,
                element: el,
                children: subChildren
            ))
        }
        return items
    }

    public static func buildNSMenu(from items: [MirroredMenuItem], target: AnyObject, action: Selector) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let keyEq = item.keyEquivalent?.lowercased() ?? ""
            let menuItem = NSMenuItem(title: item.title, action: item.children.isEmpty ? action : nil, keyEquivalent: keyEq)
            menuItem.target = item.children.isEmpty ? target : nil
            menuItem.isEnabled = item.isEnabled
            menuItem.representedObject = item.element
            if item.markChar == "✓" {
                menuItem.state = .on
            }
            if !item.children.isEmpty {
                menuItem.submenu = buildNSMenu(from: item.children, target: target, action: action)
            }
            menu.addItem(menuItem)
        }
        return menu
    }

    // MARK: - Fast WindowServer Bounds & Z-Order Inspection

    public static func onScreenNormalWindows(
        onMenuFrame: ((CGRect, Int) -> Void)? = nil
    ) -> [OnScreenWindowSnapshot] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var results: [OnScreenWindowSnapshot] = []
        results.reserveCapacity(list.count)
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0 || (onMenuFrame != nil && (layer == NSWindow.Level.mainMenu.rawValue
                      || layer == NSWindow.Level.statusBar.rawValue)),
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                  let widNum = entry[kCGWindowNumber as String] as? UInt32,
                  let pidNum = entry[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }
            if layer != 0 {
                if pidNum != getpid() { onMenuFrame?(rect, layer) }
                continue
            }
            guard rect.width >= 200, rect.height >= 100 else { continue }
            let owner = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            results.append(OnScreenWindowSnapshot(
                windowID: CGWindowID(widNum),
                pid: pid_t(pidNum),
                ownerName: owner,
                axBounds: rect
            ))
        }
        return results
    }

    /// Including a specific window also returns off-screen and closing windows.
    /// Callers rendering an overlay need the onscreen flag and a matching owner.
    nonisolated public static func liveWindowBounds(windowID: CGWindowID, visibleOwner: pid_t? = nil) -> CGRect? {
        guard windowID != 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let first = list.first,
              let boundsDict = first[kCGWindowBounds as String] as? [String: Any]
        else {
            return nil
        }
        if let visibleOwner {
            guard first[kCGWindowIsOnscreen as String] as? Bool == true,
                  first[kCGWindowNumber as String] as? UInt32 == windowID,
                  first[kCGWindowOwnerPID as String] as? Int32 == visibleOwner,
                  (first[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
        }
        return CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
    }

    private static let confirmedBareStopRoles: Set<String> = [
        "AXWindow",
        "AXToolbar",
        "AXSplitGroup",
        "AXScrollArea",
        "AXApplication"
    ]

    /// Fast AX hit-test used by `CGEventTap` to distinguish interactive titlebar controls
    /// from native traffic lights, bare OS titlebar drag regions, and ambiguous nested containers.
    static func classifyTitlebarHit(atAXPoint axPoint: CGPoint, pid: pid_t) -> NativeTitlebar.Hit {
        // This runs in the session tap on a narrow strip of the native toolbar.
        // A slow or missing AX tree must not stall unrelated pointer input.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(25))
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.012)

        var hitElement: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(appEl, Float(axPoint.x), Float(axPoint.y), &hitElement)
        guard err == .success, let startEl = hitElement else {
            return .unknown
        }

        var sawAmbiguousContainer = false
        var current: AXUIElement? = startEl
        for _ in 0..<6 {
            guard let el = current else { break }
            guard ContinuousClock.now < deadline else { return .unknown }
            AXUIElementSetMessagingTimeout(el, 0.006)
            let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute]
            var response: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attributes as CFArray, [], &response) == .success,
                  let values = response as? [AnyObject], values.count == 3 else { return .unknown }
            let role = values[0] as? String
            if role == kAXMenuBarRole { return .unknown }
            let subrole = values[1] as? String
            var actionsRef: CFArray?
            if !confirmedBareStopRoles.contains(role ?? "") {
                AXUIElementCopyActionNames(el, &actionsRef)
            }
            let actions = (actionsRef as? [String]) ?? []

            switch WindowChromeGeometry.classifyTitlebarElement(role: role, subrole: subrole, actions: actions) {
            case .trafficLight:
                return .trafficLight
            case .interactiveControl:
                return .interactiveControl
            case .ambiguousContainer:
                sawAmbiguousContainer = true
            case .dragSurface:
                if let role, confirmedBareStopRoles.contains(role) {
                    return sawAmbiguousContainer ? .ambiguousContainer : .nativeTitlebarDragSurface
                }
            }

            current = CFGetTypeID(values[2]) == AXUIElementGetTypeID() ? (values[2] as! AXUIElement) : nil
        }

        return sawAmbiguousContainer ? .ambiguousContainer : .nativeTitlebarDragSurface
    }

    // MARK: - Traffic Light Inspection & Titlebar Color Sampling

    public static func trafficLightUnionAXRect(for windowElement: AXUIElement) -> CGRect? {
        windowChrome(for: windowElement)?.mask?.frameAX
    }

    /// Computes and validates the traffic-light mask rect in the window element's own AX coordinate space.
    public static func trafficLightRelativeRect(for windowElement: AXUIElement) -> CGRect? {
        windowChrome(for: windowElement)?.mask?.relativeRect
    }

    /// ScreenCaptureKit can discard a completion during an app launch. Its
    /// async importer then waits indefinitely. End the read on cancellation
    /// or timeout and discard any late reply without retaining the overlay.
    static func titlebarRead<Value: Sendable>(
        timeout: Duration = .milliseconds(250),
        start: (@escaping @Sendable (Value?) -> Void) -> Void
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let (results, reply) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            reply.finish()
        }
        defer { deadline.cancel(); reply.finish() }
        start { value in
            if let value { reply.yield(value) }
            reply.finish()
        }
        var iterator = results.makeAsyncIterator()
        return await iterator.next()
    }

    static func sampleTitlebarStyle(
        windowID: CGWindowID, windowAXFrame: CGRect, mask: CGRect,
        excluding previewWindows: Set<CGWindowID> = []
    ) async -> TitlebarSurface? {
        guard windowID != 0, hasScreenRecordingPermission(),
              let patch = TitlebarSurface.sampleRect(window: windowAXFrame, mask: mask) else { return nil }

        // Another window can enter the sampling ring while ScreenCaptureKit
        // is running. Reject pixels covered at either end of the capture.
        let primaryHeight = primaryScreenHeight()
        let displayFrame = NSScreen.screens.lazy.map {
            WindowChromeGeometry.cocoaRectToAX($0.frame, primaryScreenHeight: primaryHeight)
        }.first { $0.contains(patch) }
        let capture = TitlebarSurface.captureRect(window: windowAXFrame, ring: patch, display: displayFrame)
        func occlusions() -> (blocked: [CGRect], overlays: Set<CGWindowID>)? {
            guard let above = CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .excludeDesktopElements], windowID
            ) as? [[String: Any]] else { return nil }
            var overlays: Set<CGWindowID> = []
            let blocked = above.compactMap { item -> CGRect? in
                guard item[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                      let alpha = item[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                      let bounds = item[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                      rect.intersects(patch) else { return nil }
                if let level = item[kCGWindowLayer as String] as? Int,
                   let id = item[kCGWindowNumber as String] as? CGWindowID,
                   TitlebarSurface.isDisplayOverlay(layer: level) {
                    overlays.insert(id)
                    return nil
                }
                // A native button backing entirely under the opaque cover
                // cannot affect the ring. Keep the painted center measurable.
                return mask.contains(rect) ? nil : rect
            }
            return blocked.contains(where: { $0.contains(patch) }) ? nil : (blocked, overlays)
        }
        guard let before = occlusions() else { return nil }
        let image: CGImage?
        // Isolate the material beneath software dimmers and annotation
        // overlays. Both will composite over our matching fill as well.
        let excluded = DisplayDimmingController.activeWindowIDs(intersectingAX: patch)
            .union(before.overlays).union(previewWindows)
        if #available(macOS 26, *), excluded.isEmpty {
            let config = SCScreenshotConfiguration()
            config.showsCursor = false
            config.displayIntent = .local
            config.dynamicRange = .sdr
            image = await titlebarRead { reply in
                SCScreenshotManager.captureScreenshot(rect: capture, configuration: config) { result, _ in
                    reply(result?.sdrImage)
                }
            }
        } else if #available(macOS 15.2, *), excluded.isEmpty {
            image = await titlebarRead { reply in
                SCScreenshotManager.captureImage(in: capture) { result, _ in reply(result) }
            }
        } else {
            let content: SCShareableContent? = await titlebarRead { reply in
                SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { list, _ in
                    reply(list)
                }
            }
            guard let content, !Task.isCancelled,
                  let display = content.displays.first(where: { $0.frame.contains(capture) }) else { return nil }
            let omitted = content.windows.filter { excluded.contains($0.windowID) }
            // A just-presented preview may not yet appear in the shareable
            // list. Retry after dismissal instead of sampling its old tint.
            guard previewWindows.isSubset(of: omitted.map(\.windowID)) else { return nil }
            let filter = SCContentFilter(display: display, excludingWindows: omitted)
            let config = SCStreamConfiguration()
            config.sourceRect = capture.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((capture.width * scale).rounded())
            config.height = Int((capture.height * scale).rounded())
            config.showsCursor = false
            image = await titlebarRead { reply in
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { result, _ in
                    reply(result)
                }
            }
        }
        guard let image, !Task.isCancelled, let bounds = liveWindowBounds(windowID: windowID),
              abs(bounds.minX - windowAXFrame.minX) < 1, abs(bounds.minY - windowAXFrame.minY) < 1,
              abs(bounds.width - windowAXFrame.width) < 1, abs(bounds.height - windowAXFrame.height) < 1,
              let after = occlusions(), after.overlays == before.overlays,
              let surface = TitlebarSurface(capture: image, captureRect: capture, ring: patch, mask: mask,
                                            excluding: before.blocked + after.blocked)
        else { return nil }
        if !screenCaptureLiveVerified {
            screenCaptureLiveVerified = true
            ShellLogger.log("ScreenCaptureKit composited titlebar sample verified (\(image.width)x\(image.height))")
        }
        return surface
    }

    // MARK: - Live Window Thumbnail & Snapshot (ScreenCaptureKit)

    private static var screenCaptureCooldownUntil: TimeInterval = 0
    private static var didLogScreenCaptureError = false
    public static var screenCaptureLiveVerified: Bool = false

    public static func captureWindowThumbnail(windowID: CGWindowID) async -> NSImage? {
        guard windowID != 0,
              ProcessInfo.processInfo.systemUptime >= screenCaptureCooldownUntil
        else {
            return nil
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                return nil
            }
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let config = SCStreamConfiguration()
            let scale = min(1.0, 260.0 / max(1.0, scWindow.frame.width))
            config.width = max(120, Int(scWindow.frame.width * scale))
            config.height = max(80, Int(scWindow.frame.height * scale))
            config.showsCursor = false
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            if !screenCaptureLiveVerified {
                screenCaptureLiveVerified = true
                ShellLogger.log("ScreenCaptureKit live window snapshot verified (\(cgImage.width)x\(cgImage.height))")
            }
            didLogScreenCaptureError = false
            return NSImage(cgImage: cgImage, size: NSSize(width: config.width, height: config.height))
        } catch {
            screenCaptureCooldownUntil = ProcessInfo.processInfo.systemUptime + 4.0
            if !didLogScreenCaptureError {
                didLogScreenCaptureError = true
                ShellLogger.log("ScreenCaptureKit snapshot error: \(error.localizedDescription)")
            }
            return nil
        }
    }

    public static func captureDisplaySnapshot(
        displayID: CGDirectDisplayID,
        excludingPID: pid_t? = nil,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async -> CGImage? {
        if ProcessInfo.processInfo.systemUptime >= screenCaptureCooldownUntil {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                if let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first {
                    let excludedWindows = content.windows.filter { win in
                        if let excludingPID, win.owningApplication?.processID == excludingPID {
                            return true
                        }
                        if excludingWindowIDs.contains(win.windowID) {
                            return true
                        }
                        return false
                    }
                    let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
                    let matchingScreen = NSScreen.screens.first {
                        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
                    }
                    let scale = min(2.0, matchingScreen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
                    let config = SCStreamConfiguration()
                    config.width = max(200, Int((CGFloat(scDisplay.width) * scale).rounded()))
                    config.height = max(200, Int((CGFloat(scDisplay.height) * scale).rounded()))
                    config.showsCursor = false
                    config.scalesToFit = true
                    config.captureResolution = .best

                    let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    if !screenCaptureLiveVerified {
                        screenCaptureLiveVerified = true
                        ShellLogger.log("ScreenCaptureKit live display snapshot verified (\(cgImage.width)x\(cgImage.height))")
                    }
                    didLogScreenCaptureError = false
                    return cgImage
                }
            } catch {
                screenCaptureCooldownUntil = ProcessInfo.processInfo.systemUptime + 4.0
                if !didLogScreenCaptureError {
                    didLogScreenCaptureError = true
                    ShellLogger.log("ScreenCaptureKit display snapshot error: \(error.localizedDescription)")
                }
            }
        }

        return await captureDisplayFallbackCGImage()
    }

    private static func captureDisplayFallbackCGImage() async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("win11-snip-fallback-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tmpURL) }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-t", "png", tmpURL.path]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0,
                      let source = CGImageSourceCreateWithURL(tmpURL as CFURL, nil)
                else {
                    return nil
                }
                return CGImageSourceCreateImageAtIndex(source, 0, nil)
            } catch {
                return nil
            }
        }.value
    }

    // MARK: - Attribute Helpers

    private static func childElements(of element: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement]
        else {
            return []
        }
        return list
    }

    private static func stringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else {
            return nil
        }
        return ref as? String
    }

    private static func boolAttribute(_ element: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else {
            return nil
        }
        return ref as? Bool
    }

    private static func rectAttribute(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}

private extension CGRect {
    var area: CGFloat {
        isNull || isEmpty ? 0 : width * height
    }
}
