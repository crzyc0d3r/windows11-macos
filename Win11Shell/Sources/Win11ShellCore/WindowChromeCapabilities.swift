import CoreGraphics

public enum WindowCaptionButton: Hashable, Sendable {
    case minimize, maximize, close
}

public struct WindowChromeCapabilities: Equatable, Sendable {
    public let allowsClose: Bool
    public let allowsMinimize: Bool
    public let allowsMaximize: Bool
    public let allowsResize: Bool
    public let showsAppMenus: Bool
    public let isDialog: Bool
    private let nativeMinimumSize: CGSize

    public static let standard = WindowChromeCapabilities(
        closeEnabled: true, minimizeEnabled: true, zoomEnabled: true
    )
    public static let buttonWidth: CGFloat = 46

    /// A missing button is distinct from one explicitly disabled by the app.
    public init(
        role: String? = "AXWindow", subrole: String? = "AXStandardWindow",
        isModal: Bool = false, hasAttachedSheet: Bool = false,
        closeEnabled: Bool? = nil, minimizeEnabled: Bool? = nil,
        zoomEnabled: Bool? = nil, fullScreenEnabled: Bool? = nil,
        isResizable: Bool? = nil, isFileExplorer: Bool = false,
        nativeMinimumSize: CGSize = .zero, nativeMaximumSize: CGSize = .zero,
        ownerBundleID: String? = nil
    ) {
        self.nativeMinimumSize = nativeMinimumSize
        isDialog = isModal || hasAttachedSheet || role == "AXSheet"
            || subrole == "AXDialog" || subrole == "AXSystemDialog"
        showsAppMenus = !isDialog && role == "AXWindow" && (subrole == nil || subrole == "AXStandardWindow")

        // File Explorer hides its native buttons while the shell is running.
        let hiddenByExplorer = isFileExplorer && showsAppMenus
        allowsClose = !hasAttachedSheet && (closeEnabled ?? hiddenByExplorer)
        allowsMinimize = !isDialog && (minimizeEnabled ?? hiddenByExplorer)
        // AXFullScreenButton can put the app in another Space. Only native
        // Zoom indicates that a window can expand on the current desktop.
        let canZoom = zoomEnabled ?? (hiddenByExplorer && fullScreenEnabled == nil)
        let fixedWidth = nativeMinimumSize.width > 0 && nativeMaximumSize.width == nativeMinimumSize.width
        let fixedHeight = nativeMinimumSize.height > 0 && nativeMaximumSize.height == nativeMinimumSize.height
        // System Settings can report a height-only Zoom and writable AXSize
        // without publishing its fixed width. Honor a measured width range.
        let unknownSettingsWidth = ownerBundleID == "com.apple.systempreferences"
            && !(nativeMinimumSize.width > 0 && nativeMaximumSize.width > nativeMinimumSize.width)
        allowsMaximize = showsAppMenus && canZoom && isResizable != false
            && !fixedWidth && !fixedHeight && !unknownSettingsWidth
        // A fixed-width window can still resize vertically, and some apps
        // expose writable AXSize without any native green button.
        allowsResize = !isDialog && !(fixedWidth && fixedHeight)
            && (isResizable ?? (canZoom || fullScreenEnabled == true))
    }

    /// Preserve an already smaller dimension until the user expands it.
    public func resizeMinimum(for start: CGSize, isFileExplorer: Bool) -> CGSize {
        let base = isFileExplorer ? CGSize(width: 920, height: 580) : CGSize(width: 260, height: 160)
        return CGSize(
            width: min(start.width, max(base.width, nativeMinimumSize.width)),
            height: min(start.height, max(base.height, nativeMinimumSize.height))
        )
    }

    public var buttons: [WindowCaptionButton] {
        var result: [WindowCaptionButton] = []
        if allowsMinimize { result.append(.minimize) }
        if allowsMaximize { result.append(.maximize) }
        if allowsClose { result.append(.close) }
        return result
    }

    public var captionWidth: CGFloat { CGFloat(buttons.count) * Self.buttonWidth }

    public func button(atDistanceFromRight distance: CGFloat) -> WindowCaptionButton? {
        guard distance >= 0 else { return nil }
        var edge = Self.buttonWidth
        for button in buttons.reversed() {
            if distance <= edge { return button }
            edge += Self.buttonWidth
        }
        return nil
    }
}
