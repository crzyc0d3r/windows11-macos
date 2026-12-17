import AppKit
import ApplicationServices
import Observation
import QuartzCore
import SwiftUI
import Win11ShellCore
import Win11ShellUI

private enum ChromeBarAppearance {
    case light, dark, notch

    init(_ scheme: ColorScheme, notch: Bool = false) {
        self = notch ? .notch : (scheme == .dark ? .dark : .light)
    }

    // Solid surfaces keep the separate rounded skirt seamless on either display.
    func fill(active: Bool) -> Color {
        switch self {
        case .light: Color(white: active ? 0.91 : 0.95)
        case .dark: Color(white: active ? 0.06 : 0.12)
        case .notch: .black
        }
    }

    private var ink: Color { self == .light ? .black : .white }
    var foreground: Color { ink.opacity(self == .light ? 0.90 : 0.96) }
    var titleForeground: NSColor { (self == .light ? NSColor.black : .white).withAlphaComponent(0.84) }
    var inactiveForeground: Color { ink.opacity(0.63) }
    var outerBorder: Color { ink.opacity(0.15) }
    var divider: Color { ink.opacity(0.10) }
    var hoverFill: Color { ink.opacity(self == .light ? 0.08 : 0.12) }
    var closeHoverFill: Color {
        self == .light ? Color(red: 0.77, green: 0.17, blue: 0.11) : Color(red: 0.91, green: 0.07, blue: 0.14)
    }

    static let floatingTopCornerRadius: CGFloat = 8
    static let windowInnerCornerRadius: CGFloat = 16
    static let cornerSkirtHeight: CGFloat = 24
    static let topRimOverlap: CGFloat = 1.5
    static let edgeRimInset: CGFloat = 1.0
}

private struct FloatingChromeCapShape: Shape {
    let barHeight: CGFloat
    let topCornerRadius: CGFloat
    let innerCornerRadius: CGFloat
    let skirtHeight: CGFloat
    var topRimOverlap: CGFloat = ChromeBarAppearance.topRimOverlap
    var edgeRimInset: CGFloat = ChromeBarAppearance.edgeRimInset
    var roundTopLeft: Bool = true
    var roundTopRight: Bool = true

    func path(in rect: CGRect) -> Path {
        let outer = UnevenRoundedRectangle(
            topLeadingRadius: roundTopLeft ? topCornerRadius : 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: roundTopRight ? topCornerRadius : 0,
            style: .continuous
        ).path(in: rect)

        guard skirtHeight > 0.5,
              innerCornerRadius > 0.5,
              rect.height > barHeight + 0.5
        else {
            return outer
        }

        let leftInset: CGFloat = roundTopLeft ? edgeRimInset : 0
        let rightInset: CGFloat = roundTopRight ? edgeRimInset : 0
        let leftExtend: CGFloat = roundTopLeft ? 0 : innerCornerRadius * 2
        let rightExtend: CGFloat = roundTopRight ? 0 : innerCornerRadius * 2
        let cutoutY = rect.minY + barHeight + topRimOverlap
        let cutoutRect = CGRect(
            x: rect.minX + leftInset - leftExtend,
            y: cutoutY,
            width: max(0, rect.width - leftInset - rightInset + leftExtend + rightExtend),
            height: max(rect.height - barHeight - topRimOverlap + innerCornerRadius * 2, innerCornerRadius * 3)
        )
        let cutout = RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous).path(in: cutoutRect)
        return outer.subtracting(cutout)
    }
}

private struct CornerSkirtCutoutShape: Shape {
    let innerCornerRadius: CGFloat
    var topRimOverlap: CGFloat = ChromeBarAppearance.topRimOverlap
    var edgeRimInset: CGFloat = ChromeBarAppearance.edgeRimInset
    var roundTopLeft: Bool = true
    var roundTopRight: Bool = true

    func path(in rect: CGRect) -> Path {
        let outer = Rectangle().path(in: rect)
        guard innerCornerRadius > 0.5, rect.width > 2, rect.height > topRimOverlap + 0.5 else {
            return outer
        }
        let leftInset: CGFloat = roundTopLeft ? edgeRimInset : 0
        let rightInset: CGFloat = roundTopRight ? edgeRimInset : 0
        let leftExtend: CGFloat = roundTopLeft ? 0 : innerCornerRadius * 2
        let rightExtend: CGFloat = roundTopRight ? 0 : innerCornerRadius * 2
        let cutoutRect = CGRect(
            x: rect.minX + leftInset - leftExtend,
            y: rect.minY + topRimOverlap,
            width: max(0, rect.width - leftInset - rightInset + leftExtend + rightExtend),
            height: max(0, rect.height - topRimOverlap + innerCornerRadius * 2)
        )
        let cutout = RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous).path(in: cutoutRect)
        return outer.subtracting(cutout)
    }
}

private struct OccludedBarMaskShape: Shape {
    let occludedLocalRects: [CGRect]

    func path(in rect: CGRect) -> Path {
        Path(WindowChromeGeometry.visibleBarClip(in: rect, excluding: occludedLocalRects))
    }
}

private final class ChromeBarHostingView<Content: View>: NSHostingView<Content> {
    var isResizeAllowed = false {
        didSet {
            if !isResizeAllowed { resetResizeCursor() }
        }
    }
    var logicalBarInPanel = CGRect.zero
    var isLeftClipped = false
    var isRightClipped = false
    var onResizeHoverChange: ((Bool) -> Void)?

    private var resizeTrackingArea: NSTrackingArea?
    private var currentResizeEdge: WindowChromeGeometry.WindowResizeEdge? {
        didSet {
            if (oldValue == nil) != (currentResizeEdge == nil) {
                onResizeHoverChange?(currentResizeEdge != nil)
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let resizeTrackingArea {
            removeTrackingArea(resizeTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            // This nonactivating panel never becomes key. AppKit does not support
            // .cursorUpdate with .activeAlways, so set the real cursor on motion.
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        resizeTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateResizeCursor(forWindowPoint: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateResizeCursor(forWindowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        resetResizeCursor()
    }

    func resetResizeCursor() {
        guard currentResizeEdge != nil else { return }
        currentResizeEdge = nil
        NSCursor.arrow.set()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The outer handles take priority over the SwiftUI button tracking
        // areas. The rest of each button stays clickable.
        if resizeEdge(atViewPoint: convert(point, from: superview)) != nil { return self }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isResizeAllowed, !logicalBarInPanel.isEmpty else { return }
        for (rect, edge) in WindowChromeGeometry.captionCursorRects(bar: logicalBarInPanel,
                bounds: bounds, leftClipped: isLeftClipped, rightClipped: isRightClipped) {
            let viewRect = isFlipped ? rect : CGRect(x: rect.minX, y: bounds.maxY - rect.maxY,
                                                     width: rect.width, height: rect.height)
            addCursorRect(viewRect, cursor: Self.cursor(for: edge))
        }
    }

    func updateResizeCursor(forWindowPoint windowPoint: NSPoint) {
        let pt = convert(windowPoint, from: nil)
        if let edge = resizeEdge(atViewPoint: pt) {
            currentResizeEdge = edge
            Self.cursor(for: edge).set()
        } else {
            resetResizeCursor()
            let y = isFlipped ? pt.y : bounds.maxY - pt.y
            if bounds.contains(pt), y >= logicalBarInPanel.maxY { NSCursor.arrow.set() }
        }
    }

    fileprivate func resizeEdge(atViewPoint pt: NSPoint) -> WindowChromeGeometry.WindowResizeEdge? {
        guard isResizeAllowed, bounds.contains(pt) else { return nil }
        let topLeftPt = CGPoint(x: pt.x, y: isFlipped ? pt.y : (bounds.height - pt.y))
        let bar = logicalBarInPanel
        guard !bar.isEmpty else { return nil }
        let trackingFrame = CGRect(x: bar.minX, y: bar.minY, width: bar.width, height: bounds.height - bar.minY)
        return WindowChromeGeometry.windowResizeEdge(
            atAXPoint: topLeftPt, combinedFrameAX: trackingFrame, titleBarHeight: bar.height,
            isLeftClipped: isLeftClipped,
            isRightClipped: isRightClipped,
            isBottomClipped: true
        )
    }

    static func cursor(for edge: WindowChromeGeometry.WindowResizeEdge) -> NSCursor {
        switch edge {
        case .top:
            return NSCursor.frameResize(position: .top, directions: .all)
        case .bottom:
            return NSCursor.frameResize(position: .bottom, directions: .all)
        case .left:
            return NSCursor.frameResize(position: .left, directions: .all)
        case .right:
            return NSCursor.frameResize(position: .right, directions: .all)
        case .topLeft:
            return NSCursor.frameResize(position: .topLeft, directions: .all)
        case .topRight:
            return NSCursor.frameResize(position: .topRight, directions: .all)
        case .bottomLeft:
            return NSCursor.frameResize(position: .bottomLeft, directions: .all)
        case .bottomRight:
            return NSCursor.frameResize(position: .bottomRight, directions: .all)
        }
    }
}

private final class OccludedBarHostingView<Content: View>: NSHostingView<Content> {
    var occludedLocalRects: [CGRect] = []

    func isTopLeftPointOccluded(_ topLeftPt: CGPoint) -> Bool {
        occludedLocalRects.contains { $0.contains(topLeftPt) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let topLeftPt = CGPoint(x: local.x, y: isFlipped ? local.y : (bounds.height - local.y))
        if isTopLeftPointOccluded(topLeftPt) {
            return nil
        }
        return super.hitTest(point)
    }
}

@MainActor
@Observable
public final class WindowChromeBarState {
    public var appName: String = ""
    public var appIcon: NSImage?
    public var windowTitle: String = ""
    public var menuItems: [MirroredMenuItem] = []
    public var capabilities = WindowChromeCapabilities.standard
    var isHoveringResizeEdge = false
    var trackingOffset = CGPoint.zero
    public var isMaximized: Bool = false
    public var barWidth: CGFloat = 600
    public var barHeight = CGFloat(Win11Config.default.windowBarHeight)
    public var cornerSkirtHeight: CGFloat = 0
    public var isLeftEdgeClipped: Bool = false
    public var isRightEdgeClipped: Bool = false
    public var isNotchDocked: Bool = false
    public var leftNotchWidth: CGFloat = 0
    public var notchWidth: CGFloat = 0
    public var rightNotchWidth: CGFloat = 0
    public var showSnapLayouts: Bool = false
    public var hoveredButton: String?
}

@MainActor
@Observable
private final class CornerSkirtState {
    var isLeftEdgeClipped: Bool = false
    var isRightEdgeClipped: Bool = false
}

@MainActor
@Observable
private final class BackgroundChromeBarState {
    var appIcon: NSImage?
    var windowTitle: String = ""
    var capabilities = WindowChromeCapabilities.standard
    var isMaximized: Bool = false
    var barHeight = CGFloat(Win11Config.default.windowBarHeight)
    var cornerSkirtHeight: CGFloat = 0
    var isLeftEdgeClipped: Bool = false
    var isRightEdgeClipped: Bool = false
    var isNotchDocked: Bool = false
    var leftNotchWidth: CGFloat = 0
    var notchWidth: CGFloat = 0
    var rightNotchWidth: CGFloat = 0
    var occludedLocalRects: [CGRect] = []
}

@MainActor
public final class WindowChromeBarController: NSObject {
    public var onInteractionStateChanged: (@MainActor (Bool) -> Void)?
    var guardedMouseLocation: ((CGPoint, Bool, Int64) -> CGPoint?)?
    var onTitleDragEnded: ((CGPoint) -> Void)?
    weak var snippingTool: SnippingToolController?
    private var snipOwnsPress = false

    @MainActor
    private struct CachedWindowMeta {
        let samples = TitlebarSamples()
        let pid: pid_t
        let isStandard: Bool
        var isFullScreen: Bool
        var title: String
        var trafficLightRelOffset: CGRect?
        var replaceableTitleHeight: CGFloat = 0
        var element: AXUIElement?
        var capabilities = WindowChromeCapabilities(role: nil, subrole: nil)
        var windowSize: CGSize
        var checkedAt: TimeInterval
        var lastMeasurement: TimeInterval?
    }

    private struct BackgroundMaskEntry {
        let panel: NonActivatingFloatingPanel
        let view: TrafficLightMaskNSView
        let pid: pid_t
        var axRect: CGRect
        var baseOccludingRectsAX: [CGRect]
    }

    private struct BackgroundBarEntry {
        let panel: NonActivatingFloatingPanel
        let hostingView: OccludedBarHostingView<BackgroundChromeBarView>
        let barState: BackgroundChromeBarState
        var pid: pid_t
        var windowID: CGWindowID
        var bundleID: String
        var zOrderIndex: Int
        var axBarRect: CGRect
        var axPanelRect: CGRect
        var axWindowFrame: CGRect
        var baseOccludingRectsAX: [CGRect]
    }

    private struct ActiveWindowResize {
        let window: AXWindowInfo
        let bundleID: String
        let edge: WindowChromeGeometry.WindowResizeEdge
        let startMouseAX: CGPoint
        let startWindowFrameAX: CGRect
        let minimumSize: CGSize
        let minWindowTopAX: CGFloat
        let maxWindowBottomAX: CGFloat?
        var didCrossThreshold = false

        func frame(at mouseAX: CGPoint) -> CGRect {
            WindowChromeGeometry.resizedWindowAXFrame(
                startWindowAXFrame: startWindowFrameAX, edge: edge,
                deltaAX: CGSize(width: mouseAX.x - startMouseAX.x, height: mouseAX.y - startMouseAX.y),
                minSize: minimumSize, minWindowTopAX: minWindowTopAX, maxWindowBottomAX: maxWindowBottomAX
            )
        }
    }

    private let model: RunningAppsModel
    private let snapManager: WindowSnapManager
    private let state = WindowChromeBarState()
    private let cornerSkirtState = CornerSkirtState()
    private var panel: NonActivatingFloatingPanel?
    private var cornerSkirtPanel: NonActivatingFloatingPanel?
    private var barHostingView: ChromeBarHostingView<WindowChromeBarView>?
    private var logicalBarFrameCocoa: CGRect = .zero
    private var floatingPlacement: (anchor: FloatingCaptionPlacement, usable: CGRect)?
    private var geometryRefreshQueued = false
    private var snapPanel: NonActivatingFloatingPanel?
    private var dragOutlinePanel: NonActivatingFloatingPanel?
    private var trafficLightMaskPanel: NonActivatingFloatingPanel?
    private var trafficLightMaskView: TrafficLightMaskNSView?
    private var backgroundMasks: [CGWindowID: BackgroundMaskEntry] = [:]
    private var backgroundBars: [CGWindowID: BackgroundBarEntry] = [:]
    private var cachedWindowMeta: [CGWindowID: CachedWindowMeta] = [:]
    private var overlayLifecycle = WindowOverlayLifecycle()
    private var lastBackgroundWindows: [OnScreenWindowSnapshot]?
    private weak var dragZoneNSView: NSView?
    private weak var leftNotchDragZoneNSView: NSView?
    private var isFinishingDragDrop = false
    private var dropTint: TitlebarSamples?
    private let settingsSidebar = SettingsSidebarTint()
    private var syncTimer: Timer?
    private var fastDragSyncTimer: Timer?
    private var axObserver: AXObserver?
    private var observedPID: pid_t = 0
    private var lastMenuRefresh: TimeInterval = 0
    private var currentWindow: AXWindowInfo?
    private var currentBundleID: String = ""
    private var isDraggingTargetWindow = false
    private var explorerCaptionPress = false
    private var activeWindowResize: ActiveWindowResize?
    private var isReportingInteraction = false
    private var isExternalMouseDragging = false
    private var isBlockingNativeTitlebarDrag = false
    private var dragTargetWindow: AXWindowInfo?
    private var liveMove: LiveWindowMove?
    private var dragPresentation: WindowDragPresentation?
    private var dragCapture: (request: WindowDragCapture.Request, start: ContinuousClock.Instant,
                              task: Task<WindowDragCapture?, Never>)?
    private var waitingForCapture = false
    private var latestDragPoint: CGPoint = .zero
    private var dragReservedHeight: CGFloat = 0
    private var dragStartMouseAX: CGPoint = .zero
    private var dragWasMaximized = false
    private var dragDidCrossThreshold = false
    private var dragGeneration: UInt64 = 0
    private var dragWindowSizeAX: CGSize = .zero
    private var dragGrabOffsetAX: CGPoint = .zero
    private nonisolated static let syntheticEventTag: Int64 = 0x57313153

    private var lastNormalization: (pid: pid_t, windowID: CGWindowID, frame: CGRect)?
    private var nativeClickOnly = false
    private var mouseDragTap: CFMachPort?
    private var mouseDragRunLoopSource: CFRunLoopSource?
    private var snapDismissWork: DispatchWorkItem?

    public init(model: RunningAppsModel, snapManager: WindowSnapManager) {
        self.model = model
        self.snapManager = snapManager
        super.init()
        snapManager.replacementHeight = { [weak self] id in
            self?.cachedWindowMeta[id]?.replaceableTitleHeight ?? 0
        }
        setupPanel()
        observeWorkspace()
        syncActiveWindow()
        DispatchQueue.main.async { [weak self] in
            self?.attachAXObserverToFrontApp()
            self?.syncActiveWindow()
        }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let physicalLeftDown = CGEventSource.buttonState(.hidSystemState, button: .left)
                if !physicalLeftDown && self.isExternalMouseDragging {
                    self.stopFastDragSync()
                }
                if (self.isDraggingTargetWindow || self.activeWindowResize != nil)
                    && !self.isFinishingDragDrop && !physicalLeftDown {
                    self.cancelWindowDrag()
                } else if !physicalLeftDown && self.snapManager.currentPreviewZone != nil {
                    // A native window drag can lose its global mouse-up event.
                    self.snapManager.cancelDragPreview()
                }
                self.syncActiveWindow()
            }
        }
    }

    private func setInteractionActive(_ active: Bool) {
        guard isReportingInteraction != active else { return }
        if active {
            // The real window stays at its old coordinates under the drag
            // image. A pending screen read could otherwise cache the desktop.
            for meta in cachedWindowMeta.values { meta.samples.interruptCapture() }
        }
        isReportingInteraction = active
        onInteractionStateChanged?(active)
    }

    private func setupPanel() {
        let bar = NonActivatingFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: model.config.windowBarHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bar.allowsNotchAreaPlacement = true
        bar.animationBehavior = .none
        bar.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // Fully transparent pixels let the underlying app claim the cursor.
        bar.backgroundColor = NSColor.black.withAlphaComponent(0.01)
        bar.acceptsMouseMovedEvents = true
        bar.isOpaque = false
        bar.hasShadow = false
        bar.minSize = .zero

        let hosting = ChromeBarHostingView(rootView: WindowChromeBarView(
            state: state,
            onMenuClick: { [weak self] item, sourceView in
                self?.openMirroredMenu(item: item, anchorView: sourceView)
            },
            onOverflowMenusClick: { [weak self] items, sourceView in
                self?.openOverflowMenus(items: items, anchorView: sourceView)
            },
            onDragZoneReady: { [weak self] view in
                self?.dragZoneNSView = view
            },
            onLeftDragZoneReady: { [weak self] view in
                self?.leftNotchDragZoneNSView = view
            },
            onDragEvent: { [weak self] event in self?.handleAppKitDrag(event) },
            onDoubleClickTitle: { [weak self] in
                self?.toggleMaximizeCurrentWindow()
            },
            onMinimize: { [weak self] in
                self?.minimizeCurrentWindow()
            },
            onMaximize: { [weak self] in
                self?.toggleMaximizeCurrentWindow()
            },
            onClose: { [weak self] in
                guard let self, let win = self.currentWindow,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid else { return }
                self.requestClose(pid: win.pid, windowID: win.windowID, bundleID: self.currentBundleID,
                                  requireFocus: true)
            },
            onHoverMaximize: { [weak self] hovering, anchorRect in
                self?.handleMaximizeHover(hovering: hovering, anchorRect: anchorRect)
            }
        ))
        hosting.sizingOptions = []
        hosting.onResizeHoverChange = { [weak self] hovering in
            self?.state.isHoveringResizeEdge = hovering
        }
        barHostingView = hosting
        bar.contentView = hosting
        panel = bar

        let skirt = NonActivatingFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: ChromeBarAppearance.cornerSkirtHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        skirt.allowsNotchAreaPlacement = true
        skirt.animationBehavior = .none
        skirt.level = bar.level
        skirt.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        skirt.backgroundColor = .clear
        skirt.isOpaque = false
        skirt.hasShadow = false
        skirt.ignoresMouseEvents = true
        skirt.minSize = .zero
        let skirtHosting = NSHostingView(rootView: CornerSkirtOverlayView(state: cornerSkirtState))
        skirtHosting.sizingOptions = []
        skirt.contentView = skirtHosting
        cornerSkirtPanel = skirt
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileOverlays(with: AccessibilityBridge.onScreenNormalWindows())
            }
            Task { @MainActor [weak self] in
                if let self, let win = self.dragTargetWindow,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier != win.pid {
                    self.cancelWindowDrag()
                }
                self?.attachAXObserverToFrontApp()
                self?.syncActiveWindow()
            }
        }
        nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier ?? 0
            Task { @MainActor [weak self] in
                guard let self, pid != 0 else { return }
                if self.currentWindow?.pid == pid {
                    self.cancelWindowDrag()
                    self.stopFastDragSync()
                    self.dismissActiveOverlays()
                }
                let staleMetaIDs = self.cachedWindowMeta.keys.filter { self.cachedWindowMeta[$0]?.pid == pid }
                for wid in staleMetaIDs {
                    self.cachedWindowMeta.removeValue(forKey: wid)
                }
                let staleBarIDs = self.backgroundBars.keys.filter { self.backgroundBars[$0]?.pid == pid }
                for wid in staleBarIDs {
                    self.backgroundBars[wid]?.panel.orderOut(nil)
                    self.backgroundBars.removeValue(forKey: wid)
                }
                let staleMaskIDs = self.backgroundMasks.keys.filter { self.backgroundMasks[$0]?.pid == pid }
                for wid in staleMaskIDs {
                    self.backgroundMasks[wid]?.panel.orderOut(nil)
                    self.backgroundMasks.removeValue(forKey: wid)
                }
            }
        }
        attachAXObserverToFrontApp()
    }

    private func attachAXObserverToFrontApp() {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let pid = front.processIdentifier
        if pid == observedPID { return }

        if let existing = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(existing), .commonModes)
            axObserver = nil
        }
        observedPID = pid

        var observer: AXObserver?
        let err = AXObserverCreate(pid, { _, _, notification, refcon in
            guard let refcon else { return }
            let ctrl = Unmanaged<WindowChromeBarController>.fromOpaque(refcon).takeUnretainedValue()
            if notification as String == kAXWindowMovedNotification ||
                notification as String == kAXWindowResizedNotification {
                // This observer is installed on the main run loop. Keep at most
                // one pending geometry read, even if the app floods us with AX.
                MainActor.assumeIsolated { ctrl.scheduleGeometryRefresh() }
                return
            }
            let refreshControls = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                                   kAXSheetCreatedNotification, kAXWindowCreatedNotification].contains(notification as String)
            let sheet = notification as String == kAXSheetCreatedNotification
            let destroyed = notification as String == kAXUIElementDestroyedNotification
            Task { @MainActor in
                if destroyed { ctrl.syncOverlayPositionsFromWindowServer() }
                if refreshControls, let source = ctrl.currentWindow,
                   ctrl.isDraggingTargetWindow || ctrl.isFinishingDragDrop {
                    let focused = AccessibilityBridge.focusedWindow(for: source.pid, fallbackToFirstVisible: false)
                    if sheet || (focused.map { !CFEqual($0.element, source.element) } ?? false) {
                        ctrl.cancelWindowDrag()
                    }
                }
                if refreshControls, let wid = ctrl.currentWindow?.windowID {
                    ctrl.cachedWindowMeta[wid]?.checkedAt = 0
                }
                ctrl.syncActiveWindow()
            }
        }, &observer)

        guard err == .success, let observer else { return }
        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let notifications = [
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification,
            kAXWindowCreatedNotification,
            kAXUIElementDestroyedNotification,
            kAXSheetCreatedNotification,
            kAXWindowMovedNotification,
            kAXWindowResizedNotification,
            kAXTitleChangedNotification,
            kAXWindowMiniaturizedNotification
        ]
        for n in notifications {
            AXObserverAddNotification(observer, appEl, n as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserver = observer
    }

    private func scheduleGeometryRefresh() {
        guard !geometryRefreshQueued, activeWindowResize == nil else { return }
        geometryRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.geometryRefreshQueued = false
            if self.liveMove != nil {
                // A delayed app can publish its new frame after the AX write
                // returns. Follow that notification without waiting for a tick.
                self.syncOverlayPositionsFromWindowServer()
                return
            }
            guard !self.isDraggingTargetWindow, !self.isFinishingDragDrop, self.activeWindowResize == nil else { return }
            if self.currentWindow != nil && CGEventSource.buttonState(.hidSystemState, button: .left) {
                // AX can notify before the new frame reaches Window Server.
                // A no-change read during a press needs no menu/metadata scan.
                self.syncOverlayPositionsFromWindowServer()
            } else {
                self.syncActiveWindow()
            }
        }
    }

    public func syncActiveWindow() {
        dismissInactiveOwner()
        if isDraggingTargetWindow || isFinishingDragDrop || activeWindowResize != nil {
            return
        }
        // A native move can generate hundreds of AX notifications per second.
        // Keep only geometry live until release rather than enumerating menus
        // and other applications on every such notification.
        if isExternalMouseDragging, currentWindow != nil {
            syncOverlayPositionsFromWindowServer()
            return
        }
        // Electron apps can move from custom title regions, including those
        // without an AX button row. Follow actual motion without claiming
        // the app's click or treating text and tab drags as snap gestures.
        if let win = currentWindow, CGEventSource.buttonState(.hidSystemState, button: .left),
           let live = overlayFrame(for: win), live != win.axFrame {
            startExternalFollow()
            followWindow(win, bounds: live)
            return
        }

        guard model.config.showWindowChromeBar,
              let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier,
              bundleID != "com.apple.finder",
              model.config.usesExternalBar(for: bundleID),
              let win = AccessibilityBridge.focusedWindow(for: front.processIdentifier),
              !overlayLifecycle.isDismissing(win.windowID, pid: win.pid),
              !win.isMinimized,
              !win.isFullScreen,
              let screen = AccessibilityBridge.screenContaining(axFrame: win.axFrame)
        else {
            hideBar()
            return
        }

        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let focusChanged = currentWindow?.windowID != win.windowID || currentWindow?.pid != win.pid
        if focusChanged, currentWindow != nil { dismissActiveOverlays() }
        let meta = windowMeta(
            for: win, isFileExplorer: bundleID == model.config.fileExplorerBundleID, forceRefresh: focusChanged
        )
        let reservation = snapManager.reservedHeight(for: win.windowID, bundleID: bundleID)
        var effectiveWin = win
        var effectiveScreen = screen
        if !isDraggingTargetWindow
            && activeWindowResize == nil
            && !isExternalMouseDragging
            && !CGEventSource.buttonState(.hidSystemState, button: .left)
            && NSEvent.pressedMouseButtons == 0 {
            if WindowChromeGeometry.shouldAutoNormalizeFocusedWindow(
                axFrame: win.axFrame,
                screenFrameCocoa: screen.frame,
                visibleFrameCocoa: screen.shellWorkFrame,
                primaryScreenHeight: primaryH,
                barHeight: reservation,
                taskbarHeight: CGFloat(model.config.taskbarHeight),
                safeAreaTopInset: 0,
                maximizedCaptionHeight: snapManager.maximizedCaptionHeight(on: screen, bundleID: bundleID)
            ) {
                let attempted = lastNormalization?.pid == win.pid && lastNormalization?.windowID == win.windowID
                    && lastNormalization?.frame == win.axFrame
                if !attempted,
                   let normalized = WindowChromeGeometry.normalizedAXFrame(
                    forAXWindowFrame: win.axFrame,
                    screenFrameCocoa: screen.frame,
                    visibleFrameCocoa: screen.shellWorkFrame,
                    primaryScreenHeight: primaryH,
                    barHeight: reservation,
                    taskbarHeight: CGFloat(model.config.taskbarHeight),
                    safeAreaTopInset: 0,
                    maximizedCaptionHeight: snapManager.maximizedCaptionHeight(on: screen, bundleID: bundleID)
                   ) {
                    lastNormalization = (win.pid, win.windowID, win.axFrame)
                    AccessibilityBridge.applyWindowChange(win, to: normalized)
                    let liveAX = AccessibilityBridge.liveWindowBounds(windowID: win.windowID) ?? normalized
                    if abs(liveAX.minX - normalized.minX) > 2
                        || abs(liveAX.minY - normalized.minY) > 2
                        || abs(liveAX.width - normalized.width) > 2
                        || abs(liveAX.height - normalized.height) > 2 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                            self?.syncActiveWindow()
                        }
                    }
                    effectiveWin = AXWindowInfo(
                        pid: win.pid,
                        windowID: win.windowID,
                        title: win.title,
                        axFrame: liveAX,
                        isMinimized: win.isMinimized,
                        isFullScreen: win.isFullScreen,
                        element: win.element
                    )
                    effectiveScreen = AccessibilityBridge.screenContaining(axFrame: liveAX) ?? screen
                }
            } else {
                lastNormalization = nil
            }
        }

        // AX may return the old focused window after a close or return its
        // pre-drag position. Recheck after potentially blocking AX calls.
        guard let visibleFrame = overlayFrame(for: effectiveWin) else {
            hideBar()
            return
        }
        effectiveWin = effectiveWin.withFrame(visibleFrame)
        effectiveScreen = AccessibilityBridge.screenContaining(axFrame: visibleFrame) ?? effectiveScreen
        guard let layout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: effectiveWin.axFrame,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: effectiveScreen.frame,
            visibleFrameCocoa: effectiveScreen.shellWorkFrame,
            safeAreaTopInset: 0,
            auxiliaryTopLeftWidth: effectiveScreen.auxiliaryTopLeftArea?.width ?? 0,
            auxiliaryTopRightWidth: effectiveScreen.auxiliaryTopRightArea?.width ?? 0,
            barHeight: CGFloat(model.config.windowBarHeight),
            taskbarHeight: CGFloat(model.config.taskbarHeight),
            replacingTitleHeight: meta.replaceableTitleHeight,
            maximizedCaptionHeight: snapManager.maximizedCaptionHeight(on: effectiveScreen, bundleID: bundleID)
        ) else {
            hideBar()
            return
        }
        let barRect = layout.frameCocoa
        let barAXRect = WindowChromeGeometry.cocoaRectToAX(barRect, primaryScreenHeight: primaryH)
        let snapshots = overlayWindows(AccessibilityBridge.onScreenNormalWindows())
        guard overlayLifecycle.canUseActiveBar(
            id: effectiveWin.windowID, pid: effectiveWin.pid, caption: barAXRect, snapshots: snapshots
        ) else {
            hideBar()
            return
        }
        let windowCocoa = WindowChromeGeometry.axRectToCocoa(effectiveWin.axFrame, primaryScreenHeight: primaryH)
        let isMaximized = snapManager.isWindowMaximized(effectiveWin, on: effectiveScreen)
        let (_, rawSkirt) = WindowChromeGeometry.renderedBarPanelFrame(
            for: layout,
            windowCocoaFrame: windowCocoa,
            skirtHeight: ChromeBarAppearance.cornerSkirtHeight
        )
        let effectiveSkirt: CGFloat = (layout.isNotchDocked || isMaximized) ? 0 : rawSkirt
        let leftClipped = windowCocoa.minX < barRect.minX - 1.0
        let rightClipped = windowCocoa.maxX > barRect.maxX + 1.0
        logicalBarFrameCocoa = barRect

        let contextChanged = focusChanged || state.capabilities != meta.capabilities
        if contextChanged {
            snapDismissWork?.cancel()
            snapPanel?.orderOut(nil)
            snapManager.cancelDragPreview()
        }
        state.capabilities = meta.capabilities
        currentWindow = effectiveWin
        currentBundleID = bundleID
        state.appName = front.localizedName ?? bundleID
        state.appIcon = AppIconCache.icon(forBundleID: bundleID, url: front.bundleURL, size: 16)
        state.windowTitle = effectiveWin.title.isEmpty ? state.appName : effectiveWin.title
        state.isMaximized = isMaximized
        state.barWidth = barRect.width
        state.barHeight = barRect.height
        state.cornerSkirtHeight = effectiveSkirt
        state.isLeftEdgeClipped = leftClipped
        state.isRightEdgeClipped = rightClipped
        state.isNotchDocked = layout.isNotchDocked
        state.leftNotchWidth = layout.leftNotchWidth
        state.notchWidth = layout.notchWidth
        state.rightNotchWidth = layout.rightNotchWidth

        removeBackgroundOverlays(for: effectiveWin.windowID)
        syncActivePanel(on: effectiveScreen)

        syncCornerSkirtPanel(
            barRect: barRect,
            effectiveSkirt: effectiveSkirt,
            leftClipped: leftClipped,
            rightClipped: rightClipped
        )

        syncTrafficLightMask(
            for: effectiveWin,
            meta: meta,
            primaryScreenHeight: primaryH,
            barAXRect: barAXRect
        )
        rememberFloatingPlacement(window: windowCocoa, on: effectiveScreen)
        syncBackgroundOverlays(
            frontWindowID: effectiveWin.windowID,
            frontBarAXRect: barAXRect,
            primaryScreenHeight: primaryH,
            snapshots: snapshots
        )
        // Place all pieces before fetching a possibly slow application menu.
        let now = ProcessInfo.processInfo.systemUptime
        if !meta.capabilities.showsAppMenus {
            if !state.menuItems.isEmpty { state.menuItems = [] }
        } else if contextChanged || now - lastMenuRefresh >= 1 {
            lastMenuRefresh = now
            state.menuItems = AccessibilityBridge.readAppMenuBar(pid: effectiveWin.pid).filter(\.isEnabled)
        }
    }

    private var canResizeCurrentWindow: Bool {
        state.capabilities.allowsResize && !state.isNotchDocked && !state.isMaximized
    }

    private func syncActivePanel(on screen: NSScreen) {
        guard let panel else { return }
        let wasResizable = barHostingView?.isResizeAllowed
        let oldBar = barHostingView?.logicalBarInPanel
        let oldLeft = barHostingView?.isLeftClipped
        let oldRight = barHostingView?.isRightClipped
        barHostingView?.isResizeAllowed = mouseDragTap != nil && canResizeCurrentWindow
        barHostingView?.isLeftClipped = state.isLeftEdgeClipped
        barHostingView?.isRightClipped = state.isRightEdgeClipped
        updatePanelLevel(for: logicalBarFrameCocoa, on: screen)

        // Use the same logical edge for drawing, cursor tracking and the event tap.
        // The extra hit area is transparent and never shifts the caption buttons.
        let bar = logicalBarFrameCocoa
        let panelFrame = mouseDragTap != nil && canResizeCurrentWindow
            ? WindowChromeGeometry.resizeTrackingFrame(
                barCocoa: bar, screenCocoa: screen.frame, skirtHeight: state.cornerSkirtHeight,
                leftClipped: state.isLeftEdgeClipped, rightClipped: state.isRightEdgeClipped
            ) : bar
        state.trackingOffset = CGPoint(x: bar.minX - panelFrame.minX, y: panelFrame.maxY - bar.maxY)
        barHostingView?.logicalBarInPanel = CGRect(origin: state.trackingOffset, size: bar.size)
        setPanelFrameFast(panel, to: panelFrame)
        if let host = barHostingView, wasResizable != host.isResizeAllowed || oldBar != host.logicalBarInPanel ||
            oldLeft != host.isLeftClipped || oldRight != host.isRightClipped {
            panel.invalidateCursorRects(for: host)
        }
        if !panel.isVisible {
            panel.displayIfNeeded()
            panel.orderFrontRegardless()
        }
    }

    private func syncCornerSkirtPanel(
        barRect: CGRect,
        effectiveSkirt: CGFloat,
        leftClipped: Bool,
        rightClipped: Bool
    ) {
        cornerSkirtState.isLeftEdgeClipped = leftClipped
        cornerSkirtState.isRightEdgeClipped = rightClipped

        guard effectiveSkirt > 0.5, let cornerSkirtPanel else {
            cornerSkirtPanel?.orderOut(nil)
            return
        }

        let skirtRect = CGRect(
            x: barRect.minX,
            y: barRect.minY - effectiveSkirt,
            width: barRect.width,
            height: effectiveSkirt
        )
        if let panel, cornerSkirtPanel.level != panel.level {
            cornerSkirtPanel.level = panel.level
        }
        setPanelFrameFast(cornerSkirtPanel, to: skirtRect)
        if !cornerSkirtPanel.isVisible {
            cornerSkirtPanel.displayIfNeeded()
            cornerSkirtPanel.orderFrontRegardless()
        }
    }

    private func dismissActiveOverlays() {
        floatingPlacement = nil
        clearDragCapture()
        currentWindow = nil
        lastBackgroundWindows = nil
        snapDismissWork?.cancel()
        logicalBarFrameCocoa = .zero
        panel?.orderOut(nil)
        cornerSkirtPanel?.orderOut(nil)
        snapPanel?.orderOut(nil)
        dragOutlinePanel?.orderOut(nil)
        barHostingView?.resetResizeCursor()
        trafficLightMaskPanel?.orderOut(nil)
    }

    private func dismissInactiveOwner() {
        guard let win = currentWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier != win.pid else { return }
        stopFastDragSync()
        if dragTargetWindow?.pid == win.pid || activeWindowResize?.window.pid == win.pid || isFinishingDragDrop {
            cancelWindowDrag()
        }
        dismissActiveOverlays()
    }

    private func removeBackgroundOverlays(for id: CGWindowID) {
        backgroundBars.removeValue(forKey: id)?.panel.orderOut(nil)
        backgroundMasks.removeValue(forKey: id)?.panel.orderOut(nil)
    }

    private func hideBar() {
        dismissActiveOverlays()
        if !model.config.showWindowChromeBar {
            hideAllBackgroundOverlays()
        } else {
            syncBackgroundOverlays(
                frontWindowID: nil,
                frontBarAXRect: nil,
                primaryScreenHeight: AccessibilityBridge.primaryScreenHeight()
            )
        }
    }

    private func hideAllBackgroundMasks() {
        for (_, entry) in backgroundMasks {
            entry.panel.orderOut(nil)
        }
        backgroundMasks.removeAll()
    }

    private func hideAllBackgroundBars() {
        for (_, entry) in backgroundBars {
            entry.panel.orderOut(nil)
        }
        backgroundBars.removeAll()
    }

    private func hideAllBackgroundOverlays() {
        hideAllBackgroundMasks()
        hideAllBackgroundBars()
    }

    private func setPanelFrameFast(_ targetPanel: NSPanel, to rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let cur = targetPanel.frame
        if abs(cur.width - rect.width) < 0.5 && abs(cur.height - rect.height) < 0.5 {
            if abs(cur.origin.x - rect.origin.x) > 0.1 || abs(cur.origin.y - rect.origin.y) > 0.1 {
                targetPanel.setFrameOrigin(rect.origin)
            }
        } else {
            targetPanel.setFrame(rect, display: true)
        }
    }

    /// Only queried for a proposed edge correction. A menu underneath a
    /// visible caption must not pull the pointer off the caption's controls.
    func isMaximizedCaption(atAXPoint point: CGPoint) -> Bool {
        let status = NSWindow.Level.statusBar.rawValue
        if state.isMaximized, let panel, panel.isVisible, panel.isOnActiveSpace,
           panel.level.rawValue > status, !panel.ignoresMouseEvents {
            let primaryHeight = AccessibilityBridge.primaryScreenHeight()
            let bar = WindowChromeGeometry.cocoaRectToAX(logicalBarFrameCocoa, primaryScreenHeight: primaryHeight)
            if bar.contains(point) {
                // The exact upper edge is excluded in Cocoa coordinates.
                let hit = CGPoint(x: point.x, y: min(primaryHeight - point.y, logicalBarFrameCocoa.maxY - 0.5))
                return NSWindow.windowNumber(at: hit, belowWindowWithWindowNumber: 0) == panel.windowNumber
            }
        }

        // Inactive captions are click-through panels. The event tap routes
        // their unoccluded controls, so AppKit's mouse hit test skips them.
        guard let entry = backgroundBars.values.first(where: { entry in
            guard entry.barState.isMaximized, entry.axBarRect.contains(point),
                  entry.panel.isVisible, entry.panel.isOnActiveSpace, entry.panel.level.rawValue > status else { return false }
            let local = CGPoint(x: point.x - entry.axBarRect.minX, y: point.y - entry.axBarRect.minY)
            return !entry.hostingView.isTopLeftPointOccluded(local)
        }), entry.panel.windowNumber > 0,
        let above = CGWindowListCopyWindowInfo(
            [.optionOnScreenAboveWindow, .excludeDesktopElements], CGWindowID(entry.panel.windowNumber)
        ) as? [[String: Any]] else { return false }
        return !above.contains { row in
            guard let layer = row[kCGWindowLayer as String] as? Int,
                  layer < Int(CGWindowLevelForKey(.cursorWindow)),
                  let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return frame.contains(point)
        }
    }

    private func barLevel(for barRect: CGRect, on screen: NSScreen, active: Bool) -> NSWindow.Level {
        // A bar partly intersecting the top cover must also sit above it. The
        // active bar stays above any overlapping raised background title bar.
        let cover = MenuBarEdgeGuard.coverFrame(
            screenFrameCocoa: screen.frame, safeAreaTopInset: screen.safeAreaInsets.top,
            barHeight: CGFloat(model.config.windowBarHeight)
        )
        let topBand = (cover?.height ?? 0) + (active ? barRect.height + ChromeBarAppearance.cornerSkirtHeight : 0)
        let base = barRect.maxY > screen.frame.maxY - topBand
            ? NSWindow.Level.statusBar.rawValue + 2
            : NSWindow.Level.floating.rawValue
        return NSWindow.Level(rawValue: base + (active ? 1 : 0))
    }

    private func updatePanelLevel(for barRect: CGRect, on screen: NSScreen) {
        guard let panel else { return }
        let targetLevel = barLevel(for: barRect, on: screen, active: true)
        if panel.level != targetLevel {
            panel.level = targetLevel
        }
        if let cornerSkirtPanel, cornerSkirtPanel.level != targetLevel {
            cornerSkirtPanel.level = targetLevel
        }
    }

    private func rememberFloatingPlacement(window: CGRect, on screen: NSScreen) {
        floatingPlacement = nil
        guard let panel, panel.isVisible, !state.isMaximized, !state.isNotchDocked,
              !state.isLeftEdgeClipped, !state.isRightEdgeClipped else { return }
        let bar = logicalBarFrameCocoa
        // Leave the edge and menu-cover bands to the complete layout pass.
        let margin = WindowChromeGeometry.topResizeOutset
        let top = screen.shellWorkFrame.maxY
            - bar.height - ChromeBarAppearance.cornerSkirtHeight
        let bottom = screen.frame.minY + CGFloat(model.config.taskbarHeight)
        guard top > bottom else { return }
        let usable = CGRect(x: screen.frame.minX + margin, y: bottom,
                            width: screen.frame.width - 2 * margin, height: top - bottom)
        guard usable.contains(bar) else { return }
        let anchor = FloatingCaptionPlacement(
            window: window, bar: bar, panel: panel.frame,
            skirt: cornerSkirtPanel.flatMap { $0.isVisible ? $0.frame : nil },
            mask: trafficLightMaskPanel.flatMap { $0.isVisible ? $0.frame : nil }
        )
        floatingPlacement = (anchor, usable)
    }

    @discardableResult
    private func applyOverlayFramesFast(
        forLiveBounds liveBounds: CGRect,
        windowID: CGWindowID,
        primaryScreenHeight: CGFloat
    ) -> CGRect? {
        let windowCocoa = WindowChromeGeometry.axRectToCocoa(liveBounds, primaryScreenHeight: primaryScreenHeight)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // A translation needs no SwiftUI layout, AX measurement or screen
        // search. Move the cover, caption and corner fill from one sample.
        if let placement = floatingPlacement,
           let next = placement.anchor.translated(to: windowCocoa, inside: placement.usable) {
            logicalBarFrameCocoa = next.bar
            if let mask = next.mask { trafficLightMaskPanel?.setFrameOrigin(mask.origin) }
            panel?.setFrameOrigin(next.panel.origin)
            if let skirt = next.skirt { cornerSkirtPanel?.setFrameOrigin(skirt.origin) }
            return WindowChromeGeometry.cocoaRectToAX(next.bar, primaryScreenHeight: primaryScreenHeight)
        }
        floatingPlacement = nil
        guard let screen = AccessibilityBridge.screenContaining(axFrame: liveBounds)
            ?? NSScreen.main
            ?? NSScreen.screens.first,
            let layout = WindowChromeGeometry.dockedBarLayout(
                forAXWindowFrame: liveBounds,
                primaryScreenHeight: primaryScreenHeight,
                screenFrameCocoa: screen.frame,
                visibleFrameCocoa: screen.shellWorkFrame,
                safeAreaTopInset: 0,
                auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
                auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width ?? 0,
                barHeight: CGFloat(model.config.windowBarHeight),
                taskbarHeight: CGFloat(model.config.taskbarHeight),
                replacingTitleHeight: cachedWindowMeta[windowID]?.replaceableTitleHeight ?? 0,
                maximizedCaptionHeight: snapManager.maximizedCaptionHeight(on: screen, bundleID: currentBundleID)
            )
        else {
            return nil
        }

        let barRect = layout.frameCocoa
        let isMaximized = currentWindow.map {
            let temp = AXWindowInfo(
                pid: $0.pid,
                windowID: windowID,
                title: $0.title,
                axFrame: liveBounds,
                isMinimized: $0.isMinimized,
                isFullScreen: $0.isFullScreen,
                element: $0.element
            )
            return snapManager.isWindowMaximized(temp, on: screen)
        } ?? state.isMaximized
        let (_, rawSkirt) = WindowChromeGeometry.renderedBarPanelFrame(
            for: layout,
            windowCocoaFrame: windowCocoa,
            skirtHeight: ChromeBarAppearance.cornerSkirtHeight
        )
        let effectiveSkirt: CGFloat = (layout.isNotchDocked || isMaximized) ? 0 : rawSkirt
        let leftClipped = windowCocoa.minX < barRect.minX - 1.0
        let rightClipped = windowCocoa.maxX > barRect.maxX + 1.0
        logicalBarFrameCocoa = barRect

        state.isMaximized = isMaximized
        state.barWidth = barRect.width
        state.barHeight = barRect.height
        state.cornerSkirtHeight = effectiveSkirt
        state.isLeftEdgeClipped = leftClipped
        state.isRightEdgeClipped = rightClipped
        state.isNotchDocked = layout.isNotchDocked
        state.leftNotchWidth = layout.leftNotchWidth
        state.notchWidth = layout.notchWidth
        state.rightNotchWidth = layout.rightNotchWidth

        // Snap can expose the destination outside the moving preview. Put
        // the cover in place before the full-width caption's SwiftUI layout.
        let barAXRect = WindowChromeGeometry.cocoaRectToAX(barRect, primaryScreenHeight: primaryScreenHeight)
        if let win = currentWindow, let meta = cachedWindowMeta[windowID], meta.pid == win.pid {
            syncTrafficLightMask(for: win.withFrame(liveBounds), meta: meta,
                                 primaryScreenHeight: primaryScreenHeight, barAXRect: barAXRect)
        }

        syncActivePanel(on: screen)

        syncCornerSkirtPanel(
            barRect: barRect,
            effectiveSkirt: effectiveSkirt,
            leftClipped: leftClipped,
            rightClipped: rightClipped
        )

        rememberFloatingPlacement(window: windowCocoa, on: screen)
        return barAXRect
    }

    private func updateMaskVisibility(
        _ entry: BackgroundMaskEntry, frontRects: [CGRect], prepare: ((_ hidden: Bool) -> Void)? = nil
    ) {
        let occluders = entry.baseOccludingRectsAX + frontRects
        if WindowChromeGeometry.isFullyOccluded(entry.axRect, occludedBy: occluders) {
            // Prime the fill even if a later in-memory occlusion pass is
            // the first one to show this panel. Never sample through a window.
            prepare?(true)
            if entry.panel.isVisible { entry.panel.orderOut(nil) }
            return
        }
        entry.view.occludedLocalRects = WindowChromeGeometry.occludedLocalRects(in: entry.axRect, occludedBy: occluders)
        prepare?(false)
        if !entry.panel.isVisible {
            entry.panel.displayIfNeeded()
            entry.panel.orderFrontRegardless()
        }
    }

    private func foregroundOccluders(window: CGRect?, bar: CGRect?) -> [CGRect] {
        var rects: [CGRect] = []
        if let window, !window.isEmpty { rects.append(window) }
        if let bar {
            rects += WindowChromeGeometry.opaqueBarRects(
                bar, radius: state.isNotchDocked || state.isMaximized ? 0 : ChromeBarAppearance.floatingTopCornerRadius,
                roundLeft: !state.isLeftEdgeClipped, roundRight: !state.isRightEdgeClipped
            )
        }
        return rects
    }

    private func updateBackgroundMaskOcclusionInMemory(
        previous: CGRect, draggedWindowAXFrame: CGRect, draggedBarAXRect: CGRect?
    ) {
        let dynamicOccluders = foregroundOccluders(window: draggedWindowAXFrame, bar: draggedBarAXRect)
        let next = draggedWindowAXFrame.union(draggedBarAXRect ?? .null)
        // Both positions matter. Windows just uncovered need their masks
        // restored even when the cursor has already crossed the whole bar.
        func affected(_ rect: CGRect) -> Bool { rect.intersects(previous) || rect.intersects(next) }
        for entry in backgroundMasks.values where affected(entry.axRect) {
            updateMaskVisibility(entry, frontRects: dynamicOccluders)
        }
        for entry in backgroundBars.values where affected(entry.axPanelRect) || affected(entry.axWindowFrame) {
            let combinedOccluders = entry.baseOccludingRectsAX + dynamicOccluders
            if WindowChromeGeometry.isFullyOccluded(entry.axWindowFrame, occludedBy: combinedOccluders)
                || WindowChromeGeometry.isFullyOccluded(entry.axPanelRect, occludedBy: combinedOccluders) {
                if entry.panel.isVisible {
                    entry.panel.orderOut(nil)
                }
            } else {
                let occludedLocal = WindowChromeGeometry.occludedLocalRects(in: entry.axPanelRect, occludedBy: combinedOccluders)
                if entry.barState.occludedLocalRects != occludedLocal {
                    entry.barState.occludedLocalRects = occludedLocal
                    entry.hostingView.occludedLocalRects = occludedLocal
                }
                if !entry.panel.isVisible {
                    entry.panel.displayIfNeeded()
                    entry.panel.orderFrontRegardless()
                }
            }
        }
    }

    private func overlayFrame(for win: AXWindowInfo) -> CGRect? {
        overlayLifecycle.frame(
            id: win.windowID, pid: win.pid, frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            visibleFrame: AccessibilityBridge.liveWindowBounds(windowID: win.windowID, visibleOwner: win.pid)
        )
    }

    private func overlayWindows(_ snapshots: [OnScreenWindowSnapshot]) -> [OnScreenWindowSnapshot] {
        let ownPID = getpid()
        return snapshots.filter {
            $0.pid != ownPID || NSApp.window(withWindowNumber: Int($0.windowID))?.ignoresMouseEvents == false
        }
    }

    /// Reuse the taskbar's window list to retire orphaned chrome even when
    /// an app does not send AX destroy notifications (or its AX server stalls).
    func reconcileOverlays(with windows: [OnScreenWindowSnapshot]) {
        dismissInactiveOwner()
        if dragPresentation != nil, let win = currentWindow {
            // The source stays in place during the gesture. A disappearing
            // source must never leave a captured document over another app.
            if !windows.contains(where: { $0.windowID == win.windowID && $0.pid == win.pid }) {
                cancelWindowDrag()
                dismissActiveOverlays()
            }
            return
        }
        let snapshots = overlayWindows(windows)
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        if let win = currentWindow, win.windowID != 0 {
            let visible = snapshots.first { $0.windowID == win.windowID && $0.pid == win.pid }
            if visible == nil || (visible?.axBounds != win.axFrame && fastDragSyncTimer == nil) {
                syncOverlayPositionsFromWindowServer()
            }
            if currentWindow != nil, !isDraggingTargetWindow, activeWindowResize == nil,
               !overlayLifecycle.canUseActiveBar(
                id: win.windowID, pid: win.pid,
                caption: WindowChromeGeometry.cocoaRectToAX(logicalBarFrameCocoa, primaryScreenHeight: primaryH),
                snapshots: snapshots
               ) {
                dismissActiveOverlays()
            }
        }
        // Reposition inactive bars and covers from the same ordered snapshot.
        // A caption move alone is already handled by the fast path.
        let frontID = currentWindow?.windowID
        guard snapshots.filter({ $0.windowID != frontID }) != lastBackgroundWindows else { return }
        syncBackgroundOverlays(
            frontWindowID: frontID,
            frontBarAXRect: frontID == nil ? nil :
                WindowChromeGeometry.cocoaRectToAX(logicalBarFrameCocoa, primaryScreenHeight: primaryH),
            primaryScreenHeight: primaryH, snapshots: snapshots, cacheOnly: true
        )
    }

    private func syncOverlayPositionsFromWindowServer() {
        guard let win = currentWindow else { return }
        guard let liveBounds = overlayFrame(for: win) else {
            if dragTargetWindow?.windowID == win.windowID || activeWindowResize?.window.windowID == win.windowID {
                cancelWindowDrag()
            }
            stopFastDragSync()
            dismissActiveOverlays()
            return
        }
        guard activeWindowResize == nil else { return }
        if let liveMove, !isFinishingDragDrop {
            liveMove.observe(liveBounds)
            return
        }
        guard liveBounds != win.axFrame else { return }
        if !isDraggingTargetWindow, !isFinishingDragDrop, !isExternalMouseDragging,
           CGEventSource.buttonState(.hidSystemState, button: .left) {
            startExternalFollow()
        }
        followWindow(win, bounds: liveBounds)
    }

    private func followWindow(_ win: AXWindowInfo, bounds liveBounds: CGRect) {
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let oldBar = WindowChromeGeometry.cocoaRectToAX(logicalBarFrameCocoa, primaryScreenHeight: primaryH)
        let barAXRect = applyOverlayFramesFast(
            forLiveBounds: liveBounds,
            windowID: win.windowID,
            primaryScreenHeight: primaryH
        )
        if barAXRect == nil {
            // A temporarily clipped window is still alive. Retain its owner
            // so a drag back onto a display can repaint before mouse-up.
            logicalBarFrameCocoa = .zero
            panel?.orderOut(nil)
            cornerSkirtPanel?.orderOut(nil)
            trafficLightMaskPanel?.orderOut(nil)
        }
        currentWindow = win.withFrame(liveBounds)
        updateBackgroundMaskOcclusionInMemory(
            previous: oldBar.isEmpty ? win.axFrame : win.axFrame.union(oldBar),
            draggedWindowAXFrame: liveBounds, draggedBarAXRect: barAXRect
        )
    }

    private func syncBackgroundOverlays(
        frontWindowID: CGWindowID?,
        frontBarAXRect: CGRect?,
        primaryScreenHeight: CGFloat,
        snapshots input: [OnScreenWindowSnapshot]? = nil,
        cacheOnly: Bool = false
    ) {
        guard model.config.showWindowChromeBar,
              AccessibilityBridge.hasAccessibilityPermission(prompt: false)
        else {
            hideAllBackgroundOverlays()
            return
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let snapshots = input ?? overlayWindows(AccessibilityBridge.onScreenNormalWindows())
        lastBackgroundWindows = snapshots.filter { $0.windowID != frontWindowID }
        var activeMaskIDs: Set<CGWindowID> = []
        var activeBarIDs: Set<CGWindowID> = []
        var occludingRectsAX: [CGRect] = []
        // Track the moving window separately so its old position doesn't leave permanent holes.
        let frontFrame = snapshots.first { $0.windowID == frontWindowID }?.axBounds
        let frontRects = foregroundOccluders(window: frontFrame, bar: frontBarAXRect)

        var bundleIDByPID: [pid_t: String] = [:]
        var appByPID: [pid_t: NSRunningApplication] = [:]
        var resolvedPIDsThisPass: Set<pid_t> = []

        for (snapIndex, snap) in snapshots.enumerated() {
            if snap.pid == selfPID {
                occludingRectsAX.append(snap.axBounds)
                continue
            }
            if let frontWindowID, snap.windowID == frontWindowID { continue }
            if overlayLifecycle.isDismissing(snap.windowID, pid: snap.pid) {
                occludingRectsAX.append(snap.axBounds)
                continue
            }

            let app: NSRunningApplication?
            if let cachedApp = appByPID[snap.pid] {
                app = cachedApp
            } else {
                let resolved = NSRunningApplication(processIdentifier: snap.pid)
                appByPID[snap.pid] = resolved
                app = resolved
            }

            let bundleID: String
            if let cachedBID = bundleIDByPID[snap.pid] {
                bundleID = cachedBID
            } else {
                bundleID = app?.bundleIdentifier ?? ""
                bundleIDByPID[snap.pid] = bundleID
            }

            if bundleID == "com.apple.finder"
                || !model.config.usesExternalBar(for: bundleID) {
                occludingRectsAX.append(snap.axBounds)
                continue
            }

            let isFileExplorer = (bundleID == model.config.fileExplorerBundleID)
            let meta = cacheOnly ? cachedWindowMeta[snap.windowID] : resolveBackgroundWindowMeta(
                for: snap,
                allSnapshots: snapshots,
                isFileExplorer: isFileExplorer,
                resolvedPIDsThisPass: &resolvedPIDsThisPass
            )

            guard let meta, meta.pid == snap.pid, meta.isStandard, !meta.isFullScreen else {
                removeBackgroundOverlays(for: snap.windowID)
                occludingRectsAX.append(snap.axBounds)
                continue
            }

            // The foreground rects occlude the bezel only when the foreground window occupies it.
            if let screen = AccessibilityBridge.screenContaining(axFrame: snap.axBounds),
               let layout = WindowChromeGeometry.dockedBarLayout(
                forAXWindowFrame: snap.axBounds,
                primaryScreenHeight: primaryScreenHeight,
                screenFrameCocoa: screen.frame,
                visibleFrameCocoa: screen.shellWorkFrame,
                safeAreaTopInset: 0,
                auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
                auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width ?? 0,
                barHeight: CGFloat(model.config.windowBarHeight),
                taskbarHeight: CGFloat(model.config.taskbarHeight),
                replacingTitleHeight: meta.replaceableTitleHeight,
                maximizedCaptionHeight: snapManager.maximizedCaptionHeight(on: screen, bundleID: bundleID)
               ) {
                let bgBarRectCocoa = layout.frameCocoa
                let bgBarAXRect = WindowChromeGeometry.cocoaRectToAX(bgBarRectCocoa, primaryScreenHeight: primaryScreenHeight)
                let baseOccluders = occludingRectsAX

                let bgAXInfo = AXWindowInfo(
                    pid: snap.pid,
                    windowID: snap.windowID,
                    title: meta.title,
                    axFrame: snap.axBounds,
                    isMinimized: false,
                    isFullScreen: meta.isFullScreen,
                    element: AXUIElementCreateApplication(snap.pid)
                )
                let bgIsMax = snapManager.isWindowMaximized(bgAXInfo, on: screen)
                let bgWindowCocoa = WindowChromeGeometry.axRectToCocoa(snap.axBounds, primaryScreenHeight: primaryScreenHeight)
                let (renderedBgPanelCocoa, rawBgSkirt) = WindowChromeGeometry.renderedBarPanelFrame(
                    for: layout,
                    windowCocoaFrame: bgWindowCocoa,
                    skirtHeight: ChromeBarAppearance.cornerSkirtHeight
                )
                let bgEffectiveSkirt: CGFloat = bgIsMax ? 0 : rawBgSkirt
                let effectivePanelCocoa = bgEffectiveSkirt > 0.5 ? renderedBgPanelCocoa : bgBarRectCocoa
                let bgPanelAXRect = WindowChromeGeometry.cocoaRectToAX(effectivePanelCocoa, primaryScreenHeight: primaryScreenHeight)

                let fullyOccluded = WindowChromeGeometry.isFullyOccluded(bgPanelAXRect, occludedBy: baseOccluders)
                activeBarIDs.insert(snap.windowID)

                let leftClipped = bgWindowCocoa.minX < bgBarRectCocoa.minX - 1.0
                let rightClipped = bgWindowCocoa.maxX > bgBarRectCocoa.maxX + 1.0
                let displayTitle = meta.title.isEmpty ? (app?.localizedName ?? snap.ownerName) : meta.title
                let appIcon = AppIconCache.icon(forBundleID: bundleID, url: app?.bundleURL, size: 14)

                if fullyOccluded {
                    backgroundBars.removeValue(forKey: snap.windowID)?.panel.orderOut(nil)
                } else {
                    let occludedLocal = WindowChromeGeometry.occludedLocalRects(in: bgPanelAXRect, occludedBy: baseOccluders + frontRects)
                    var entry: BackgroundBarEntry
                    if let existing = backgroundBars[snap.windowID] {
                        entry = existing
                    } else {
                        let barState = BackgroundChromeBarState()
                        let hosting = OccludedBarHostingView(rootView: BackgroundChromeBarView(state: barState))
                        hosting.sizingOptions = []
                        let p = NonActivatingFloatingPanel(
                            contentRect: effectivePanelCocoa,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false
                        )
                        p.allowsNotchAreaPlacement = true
                        p.animationBehavior = .none
                        p.level = .floating
                        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
                        p.backgroundColor = .clear
                        p.isOpaque = false
                        p.hasShadow = false
                        p.ignoresMouseEvents = true
                        p.minSize = .zero
                        p.contentView = hosting

                        entry = BackgroundBarEntry(
                            panel: p,
                            hostingView: hosting,
                            barState: barState,
                            pid: snap.pid,
                            windowID: snap.windowID,
                            bundleID: bundleID,
                            zOrderIndex: snapIndex,
                            axBarRect: bgBarAXRect,
                            axPanelRect: bgPanelAXRect,
                            axWindowFrame: snap.axBounds,
                            baseOccludingRectsAX: baseOccluders
                        )
                    }

                    entry.pid = snap.pid
                    entry.bundleID = bundleID
                    entry.zOrderIndex = snapIndex
                    entry.axBarRect = bgBarAXRect
                    entry.axPanelRect = bgPanelAXRect
                    entry.axWindowFrame = snap.axBounds
                    entry.baseOccludingRectsAX = baseOccluders
                    entry.barState.appIcon = appIcon
                    entry.barState.windowTitle = displayTitle
                    entry.barState.isMaximized = bgIsMax
                    entry.barState.barHeight = bgBarRectCocoa.height
                    entry.barState.cornerSkirtHeight = bgEffectiveSkirt
                    entry.barState.isLeftEdgeClipped = leftClipped
                    entry.barState.isRightEdgeClipped = rightClipped
                    entry.barState.isNotchDocked = layout.isNotchDocked
                    entry.barState.capabilities = meta.capabilities
                    entry.barState.leftNotchWidth = layout.leftNotchWidth
                    entry.barState.notchWidth = layout.notchWidth
                    entry.barState.rightNotchWidth = layout.rightNotchWidth
                    if entry.barState.occludedLocalRects != occludedLocal {
                        entry.barState.occludedLocalRects = occludedLocal
                    }
                    entry.hostingView.occludedLocalRects = occludedLocal

                    let level = barLevel(for: bgBarRectCocoa, on: screen, active: false)
                    if entry.panel.level != level { entry.panel.level = level }
                    entry.panel.ignoresMouseEvents = true
                    setPanelFrameFast(entry.panel, to: effectivePanelCocoa)
                    if WindowChromeGeometry.isFullyOccluded(snap.axBounds, occludedBy: baseOccluders + frontRects)
                        || WindowChromeGeometry.isFullyOccluded(bgPanelAXRect, occludedBy: baseOccluders + frontRects) {
                        if entry.panel.isVisible { entry.panel.orderOut(nil) }
                    } else if !entry.panel.isVisible {
                        entry.panel.displayIfNeeded()
                        entry.panel.orderFrontRegardless()
                    }
                    backgroundBars[snap.windowID] = entry
                    occludingRectsAX.append(bgBarAXRect)
                }
            }

            if activeBarIDs.contains(snap.windowID), let offset = meta.trafficLightRelOffset {
                let rect = offset.offsetBy(dx: snap.axBounds.minX, dy: snap.axBounds.minY)
                if !WindowChromeGeometry.isFullyOccluded(rect, occludedBy: occludingRectsAX) {
                    activeMaskIDs.insert(snap.windowID)
                    let cocoaRect = WindowChromeGeometry.axRectToCocoa(rect, primaryScreenHeight: primaryScreenHeight)
                    var entry: BackgroundMaskEntry
                    if let existing = backgroundMasks[snap.windowID], existing.pid == snap.pid {
                        entry = existing
                        entry.axRect = rect
                        entry.baseOccludingRectsAX = occludingRectsAX
                    } else {
                        backgroundMasks[snap.windowID]?.panel.orderOut(nil)
                        let (panel, view) = makeTrafficLightMask(frame: cocoaRect)
                        panel.ignoresMouseEvents = true
                        entry = BackgroundMaskEntry(panel: panel, view: view, pid: snap.pid,
                                                    axRect: rect, baseOccludingRectsAX: occludingRectsAX)
                    }
                    backgroundMasks[snap.windowID] = entry
                    setPanelFrameFast(entry.panel, to: cocoaRect)
                    updateMaskVisibility(entry, frontRects: frontRects) { hidden in
                        let caption = self.backgroundBars[snap.windowID]
                        meta.samples.update(
                            view: entry.view, windowID: snap.windowID, window: snap.axBounds,
                            bar: caption?.panel, notch: caption?.barState.isNotchDocked == true,
                            mask: rect, active: false, title: meta.title, moving: hidden || self.isReportingInteraction,
                            sidebar: bundleID == "com.apple.systempreferences" && !meta.capabilities.isDialog
                                ? self.settingsSidebar : nil
                        )
                    }
                }
            }

            occludingRectsAX.append(snap.axBounds)
        }

        let staleMaskIDs = backgroundMasks.keys.filter { !activeMaskIDs.contains($0) }
        for wid in staleMaskIDs {
            backgroundMasks[wid]?.panel.orderOut(nil)
            backgroundMasks.removeValue(forKey: wid)
        }
        let staleBarIDs = backgroundBars.keys.filter { !activeBarIDs.contains($0) }
        for wid in staleBarIDs {
            backgroundBars[wid]?.panel.orderOut(nil)
            backgroundBars.removeValue(forKey: wid)
        }

        let visibleSnapshotIDs = Set(snapshots.map(\.windowID))
        for wid in Array(cachedWindowMeta.keys) where !visibleSnapshotIDs.contains(wid) {
            cachedWindowMeta.removeValue(forKey: wid)
        }
    }

    // Button positions can change without a new window ID, e.g. when tabs or toolbars move.
    // Reuse the last good measurement through a short AX timeout, never across processes.
    private func windowMeta(
        for win: AXWindowInfo,
        isFileExplorer: Bool,
        forceRefresh: Bool = false
    ) -> CachedWindowMeta {
        let now = ProcessInfo.processInfo.systemUptime
        var meta = cachedWindowMeta[win.windowID].flatMap { $0.pid == win.pid && $0.isStandard ? $0 : nil }
            ?? CachedWindowMeta(
                pid: win.pid, isStandard: true, isFullScreen: win.isFullScreen, title: win.title,
                trafficLightRelOffset: nil, windowSize: .zero, checkedAt: 0, lastMeasurement: nil
            )
        meta.title = win.title
        meta.element = win.element
        meta.isFullScreen = win.isFullScreen
        if forceRefresh || meta.windowSize != win.axFrame.size || now - meta.checkedAt >= 1 {
            meta.checkedAt = now
            // Reuse a recent offset only across animation frames. A normal
            // refresh must be able to correct an initial launch measurement.
            let recent = meta.windowSize == win.axFrame.size && now - (meta.lastMeasurement ?? 0) < 0.8
            let chrome = AccessibilityBridge.windowChrome(
                for: win.element, isFileExplorer: isFileExplorer, window: win,
                priorMask: recent ? meta.trafficLightRelOffset : nil
            )
            if let chrome { meta.capabilities = chrome.capabilities }
            guard let chrome, chrome.geometryIsStable else {
                // The window moved between reading its frame and its buttons.
                // Reuse the last good offsets and retry at the next refresh.
                meta.checkedAt = 0
                if win.windowID != 0 { cachedWindowMeta[win.windowID] = meta }
                return meta
            }
            meta.replaceableTitleHeight = chrome.replaceableTitleHeight
            meta.windowSize = win.axFrame.size
            if isFileExplorer && !meta.capabilities.isDialog {
                meta.trafficLightRelOffset = nil
            } else if let rect = chrome.mask?.relativeRect {
                meta.trafficLightRelOffset = rect
                meta.lastMeasurement = now
            } else if now - (meta.lastMeasurement ?? 0) > 5 {
                meta.trafficLightRelOffset = nil
            }
        }
        if win.windowID != 0 { cachedWindowMeta[win.windowID] = meta }
        return meta
    }

    private func resolveBackgroundWindowMeta(
        for snap: OnScreenWindowSnapshot,
        allSnapshots: [OnScreenWindowSnapshot],
        isFileExplorer: Bool,
        resolvedPIDsThisPass: inout Set<pid_t>
    ) -> CachedWindowMeta? {
        let now = ProcessInfo.processInfo.systemUptime
        let cached = cachedWindowMeta[snap.windowID].flatMap { $0.pid == snap.pid ? $0 : nil }
        if let cached, cached.windowSize == snap.axBounds.size,
           now - cached.checkedAt < (cached.trafficLightRelOffset == nil ? 2 : 4) {
            return cached
        }
        guard resolvedPIDsThisPass.insert(snap.pid).inserted else { return cached }

        // One AX enumeration per app. A temporary failure must not permanently mark a window as a popup.
        let windows = AccessibilityBridge.standardWindows(for: snap.pid)
        let visible = allSnapshots.filter { $0.pid == snap.pid && $0.windowID != currentWindow?.windowID }
        for candidate in visible {
            let id = candidate.windowID
            if let win = windows.first(where: { $0.windowID == id }) {
                _ = windowMeta(for: win, isFileExplorer: isFileExplorer)
            } else if let old = cachedWindowMeta[id], old.pid == snap.pid, old.isStandard,
                      now - old.checkedAt < 6 {
                continue
            } else {
                cachedWindowMeta[id] = CachedWindowMeta(
                    pid: snap.pid, isStandard: false, isFullScreen: false, title: "",
                    trafficLightRelOffset: nil, windowSize: candidate.axBounds.size,
                    checkedAt: now, lastMeasurement: nil
                )
            }
        }
        return cachedWindowMeta[snap.windowID]
    }

    private func makeTrafficLightMask(frame: CGRect) -> (NonActivatingFloatingPanel, TrafficLightMaskNSView) {
        let maskPanel = NonActivatingFloatingPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        maskPanel.allowsNotchAreaPlacement = true
        maskPanel.level = .floating
        maskPanel.animationBehavior = .none
        maskPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        maskPanel.backgroundColor = .clear
        maskPanel.isOpaque = false
        maskPanel.hasShadow = false

        let maskView = TrafficLightMaskNSView(frame: NSRect(origin: .zero, size: frame.size))
        maskPanel.contentView = maskView
        return (maskPanel, maskView)
    }

    private func syncTrafficLightMask(
        for win: AXWindowInfo,
        meta: CachedWindowMeta,
        primaryScreenHeight: CGFloat,
        barAXRect: CGRect
    ) {
        guard let resolvedRel = meta.trafficLightRelOffset else {
            trafficLightMaskPanel?.orderOut(nil)
            return
        }

        let axMaskRect = CGRect(
            x: win.axFrame.minX + resolvedRel.minX,
            y: win.axFrame.minY + resolvedRel.minY,
            width: resolvedRel.width,
            height: resolvedRel.height
        )

        // The title bar is above this panel. Keep covering any exposed part of the lights.
        if barAXRect.contains(axMaskRect) {
            trafficLightMaskPanel?.orderOut(nil)
            return
        }

        let cocoaMaskRect = WindowChromeGeometry.axRectToCocoa(axMaskRect, primaryScreenHeight: primaryScreenHeight)
        if trafficLightMaskPanel == nil {
            let (maskPanel, maskView) = makeTrafficLightMask(frame: cocoaMaskRect)
            trafficLightMaskPanel = maskPanel
            trafficLightMaskView = maskView
        }

        if let view = trafficLightMaskView {
            let sidebar = currentBundleID == "com.apple.systempreferences" && !meta.capabilities.isDialog
                ? settingsSidebar : nil
            meta.samples.update(
                view: view, windowID: win.windowID, window: win.axFrame,
                bar: panel, notch: state.isNotchDocked,
                mask: axMaskRect, active: true, title: meta.title, moving: isReportingInteraction,
                sidebar: sidebar,
                excluding: isFinishingDragDrop && sidebar != nil ? dragPresentation?.captureExclusions ?? [] : []
            )
            if meta.samples.isSamplingDrop { dropTint = meta.samples }
        }

        if let maskPanel = trafficLightMaskPanel {
            setPanelFrameFast(maskPanel, to: cocoaMaskRect)
            if !maskPanel.isVisible {
                maskPanel.displayIfNeeded()
                maskPanel.orderFrontRegardless()
            }
        }
    }

    // MARK: - Window Actions (delegated to WindowSnapManager)

    public func minimizeCurrentWindow() {
        guard state.capabilities.allowsMinimize, let win = currentWindow,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid else { return }
        minimizeWindow(win)
    }

    private func minimizeWindow(_ win: AXWindowInfo) {
        let id = win.windowID, pid = win.pid
        guard !win.isMinimized, !win.isFullScreen, id != kCGNullWindowID,
              AccessibilityBridge.liveWindowBounds(windowID: id, visibleOwner: pid) != nil,
              overlayLifecycle.beginDismissal(id, pid: pid) else { return }
        guard AccessibilityBridge.setMinimized(win.element, minimized: true) else {
            overlayLifecycle.finishDismissal(id, pid: pid)
            return
        }
        // hideBar() would immediately paint an inactive caption over the
        // animation. Retire only the panels belonging to the requested window.
        if currentWindow?.windowID == id, currentWindow?.pid == pid {
            dismissActiveOverlays()
        }
        removeBackgroundOverlays(for: id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.overlayLifecycle.finishDismissal(id, pid: pid)
            self?.syncActiveWindow()
        }
    }

    public func toggleMaximizeCurrentWindow() {
        guard state.capabilities.allowsMaximize else { return }
        snapManager.toggleMaximize(window: currentWindow, bundleID: currentBundleID.isEmpty ? nil : currentBundleID)
    }

    public func smartUnmaximizeOrMinimize() {
        snapManager.smartDownOrMinimize()
    }

    public func applySnapZone(_ zone: WindowSnapZone) {
        guard state.capabilities.allowsMaximize else { return }
        snapManager.applySnapZone(zone, to: currentWindow, bundleID: currentBundleID.isEmpty ? nil : currentBundleID)
        snapPanel?.orderOut(nil)
    }

    public func closeOrQuitFrontWindow() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier, bundleID != "com.hackedple.win11shell",
              let win = currentWindow.flatMap({ $0.pid == front.processIdentifier ? $0 : nil })
                ?? AccessibilityBridge.focusedWindow(for: front.processIdentifier) else { return }
        requestClose(pid: win.pid, windowID: win.windowID, bundleID: bundleID, requireFocus: true)
    }

    private func requestClose(pid: pid_t, windowID: CGWindowID, bundleID: String, requireFocus: Bool) {
        guard overlayLifecycle.beginDismissal(windowID, pid: pid) else { return }
        if currentWindow?.windowID == windowID && currentWindow?.pid == pid {
            cancelWindowDrag()
            stopFastDragSync()
            dismissActiveOverlays()
        }
        removeBackgroundOverlays(for: windowID)
        cachedWindowMeta.removeValue(forKey: windowID)

        // Retire the panels before any synchronous AX validation or press.
        // Recheck identity after yielding so a focus change cannot close a
        // different window. A rejected action immediately restores the bar.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let target = requireFocus
                ? AccessibilityBridge.focusedWindow(for: pid)
                : AccessibilityBridge.standardWindows(for: pid).first { $0.windowID == windowID }
            guard let win = target, win.windowID == windowID,
                  !requireFocus || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == bundleID,
                  let chrome = self.pressClose(win, bundleID: bundleID) else {
                self.overlayLifecycle.finishDismissal(windowID, pid: pid)
                self.syncActiveWindow()
                return
            }
            // Only the decision to quit needs to wait for the app to respond.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self else { return }
                self.overlayLifecycle.finishDismissal(windowID, pid: pid)
                self.syncActiveWindow()
                guard !chrome.capabilities.isDialog, !app.isTerminated,
                      AccessibilityBridge.hasNoWindows(pid: pid) else { return }
                switch WindowClosePolicy.decide(
                    bundleID: bundleID, standardWindowCount: 0,
                    keepAliveBundleIDs: Set(self.model.config.keepAliveBundleIDs)
                ) {
                case .closeWindow: break
                case .hideApp: app.hide()
                case .quitApp: app.terminate()
                }
            }
        }
    }

    private func pressClose(_ win: AXWindowInfo, bundleID: String) -> AccessibilityBridge.WindowChrome? {
        let isExplorer = bundleID == model.config.fileExplorerBundleID
        guard let chrome = AccessibilityBridge.windowChrome(for: win.element, isFileExplorer: isExplorer),
              chrome.capabilities.allowsClose else { return nil }
        if let close = chrome.closeButton {
            guard AccessibilityBridge.performPress(close) else { return nil }
        } else {
            // Explorer hides its native buttons. Only send its Close command
            // after the intended window has focus, including background clicks.
            guard isExplorer, !chrome.capabilities.isDialog else { return nil }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != win.pid
                || AccessibilityBridge.focusedWindow(for: win.pid)?.windowID != win.windowID {
                AccessibilityBridge.focusWindow(win)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid,
                      AccessibilityBridge.focusedWindow(for: win.pid)?.windowID == win.windowID,
                      AccessibilityBridge.windowChrome(for: win.element, isFileExplorer: true)?.capabilities.isDialog == false
                else { return }
                let source = CGEventSource(stateID: .hidSystemState)
                for isDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: isDown)
                    event?.flags = .maskCommand
                    event?.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    event?.postToPid(win.pid)
                }
            }
        }

        return chrome
    }

    // MARK: - Hardware-Level CGEventTap Window Drag Engine

    @discardableResult
    public func startMouseDragTap() -> Bool {
        if mouseDragTap != nil {
            return true
        }
        let mask = CGEventMask(
            (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.leftMouseDragged.rawValue)
                | (1 << CGEventType.rightMouseDragged.rawValue)
                | (1 << CGEventType.otherMouseDragged.rawValue)
                | (1 << CGEventType.leftMouseUp.rawValue)
                | (1 << CGEventType.mouseMoved.rawValue)
        )
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let ctrl = Unmanaged<WindowChromeBarController>.fromOpaque(userInfo).takeUnretainedValue()
                return ctrl.handleMouseTapCallback(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        mouseDragTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        mouseDragRunLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public func stopMouseDragTap() {
        cancelWindowDrag()
        cornerSkirtPanel?.orderOut(nil)
        barHostingView?.resetResizeCursor()
        stopFastDragSync()
        if let tap = mouseDragTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = mouseDragRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        mouseDragTap = nil
        mouseDragRunLoopSource = nil
        isBlockingNativeTitlebarDrag = false
        hideAllBackgroundOverlays()
    }

    nonisolated private func handleMouseTapCallback(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Task { @MainActor [weak self] in
                if let tap = self?.mouseDragTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        guard Thread.isMainThread else {
            return Unmanaged.passUnretained(event)
        }

        // Route the entire selection gesture to the overlay, including a
        // mouse-up that arrives after the overlay has been dismissed.
        let point = event.location
        let belongsToSnip = MainActor.assumeIsolated {
            if type == .leftMouseDown {
                snipOwnsPress = snippingTool?.ownsMouseDown(at: mouseCocoa(at: point)) == true
            }
            let owned = snipOwnsPress || snippingTool?.isSelecting == true
            if type == .leftMouseUp { snipOwnsPress = false }
            return owned
        }
        if belongsToSnip { return Unmanaged.passUnretained(event) }

        // Report both directions so leaving the edge immediately cancels a
        // pending dismissal. Keep ordinary content drags and resizing untouched.
        if type == .mouseMoved || type == .leftMouseDragged {
            let deltaY = event.getIntegerValueField(.mouseEventDeltaY)
            let guarded = MainActor.assumeIsolated { () -> CGPoint? in
                let titleDrag = type == .leftMouseDragged && activeWindowResize == nil &&
                    (isDraggingTargetWindow || explorerCaptionPress)
                guard type == .mouseMoved || titleDrag else { return nil }
                return guardedMouseLocation?(point, titleDrag, deltaY)
            }
            if let guarded, CGWarpMouseCursorPosition(guarded) == .success {
                event.location = guarded
            }
        }
        let locationAX = event.location
        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        let swallow = MainActor.assumeIsolated { () -> Bool in
            switch type {
            case .mouseMoved:
                trackCaptionCursor(at: locationAX)
                return false
            case .leftMouseDown:
                explorerCaptionPress = false
                return handleTapMouseDown(locationAX: locationAX, clickCount: clickCount)
            case .leftMouseDragged:
                return handleTapMouseDragged(locationAX: locationAX)
            case .leftMouseUp:
                if activeWindowResize == nil && (isDraggingTargetWindow || explorerCaptionPress) {
                    onTitleDragEnded?(locationAX)
                }
                explorerCaptionPress = false
                return handleTapMouseUp(locationAX: locationAX)
            default:
                return false
            }
        }

        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    // Non-key panels don't consistently get AppKit cursor updates. Use the
    // same geometry as mouse-down, without AX queries or a drawn cursor.
    private var trackingBackgroundCursor = false
    private func trackCaptionCursor(at point: CGPoint) {
        guard activeWindowResize == nil, !isDraggingTargetWindow else { return }
        if let panel, panel.isVisible {
            let screenPoint = mouseCocoa(at: point)
            if panel.frame.contains(screenPoint) {
                if trackingBackgroundCursor { NSCursor.arrow.set() }
                trackingBackgroundCursor = false
                if isPointInDragZone(screenPoint), let win = currentWindow,
                   dragCapture == nil, !isFinishingDragDrop {
                    prepareDragCapture(win)
                }
                barHostingView?.updateResizeCursor(forWindowPoint: panel.convertPoint(fromScreen: screenPoint))
                return
            }
            barHostingView?.resetResizeCursor()
        }
        for entry in backgroundBars.values where entry.axBarRect.contains(point) && entry.panel.isVisible {
            let bar = entry.barState
            let local = CGPoint(x: point.x - entry.axBarRect.minX, y: point.y - entry.axBarRect.minY)
            guard bar.capabilities.allowsResize, !bar.isNotchDocked, !bar.isMaximized,
                  !bar.occludedLocalRects.contains(where: { $0.contains(local) }),
                  let edge = WindowChromeGeometry.windowResizeEdge(
                    atAXPoint: point, combinedFrameAX: entry.axWindowFrame.union(entry.axBarRect),
                    titleBarHeight: entry.axBarRect.height,
                    isLeftClipped: bar.isLeftEdgeClipped, isRightClipped: bar.isRightEdgeClipped
                  ), edge == .top || edge == .topLeft || edge == .topRight else { continue }
            ChromeBarHostingView<WindowChromeBarView>.cursor(for: edge).set()
            trackingBackgroundCursor = true
            return
        }
        if trackingBackgroundCursor {
            trackingBackgroundCursor = false
            NSCursor.arrow.set()
        }
    }

    private func isPointInDragZone(_ cocoaPt: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        if let view = dragZoneNSView, view.window === panel, view.bounds.width > 8 {
            let screenRect = panel.convertToScreen(view.convert(view.bounds, to: nil))
            if screenRect.contains(cocoaPt) {
                return true
            }
        }
        if state.isNotchDocked,
           let leftView = leftNotchDragZoneNSView,
           leftView.window === panel,
           leftView.bounds.width > 8 {
            let screenRect = panel.convertToScreen(leftView.convert(leftView.bounds, to: nil))
            if screenRect.contains(cocoaPt) {
                return true
            }
        }
        if dragZoneNSView != nil {
            return false
        }
        let f = logicalBarFrameCocoa.width > 0 ? logicalBarFrameCocoa : panel.frame
        let leftInset: CGFloat = min(220, f.width * 0.35)
        let rightInset = state.capabilities.captionWidth
        guard f.width > leftInset + rightInset else { return false }
        let fallbackRect = CGRect(
            x: f.minX + leftInset,
            y: f.minY,
            width: f.width - leftInset - rightInset,
            height: f.height
        )
        return fallbackRect.contains(cocoaPt)
    }

    // A resize uses a click-through outline so the app reflows once at release.
    private func showDragOutline(for frameAX: CGRect) {
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let window = WindowChromeGeometry.axRectToCocoa(frameAX, primaryScreenHeight: primaryH)
        guard let resize = activeWindowResize else { return }
        let height = snapManager.reservedHeight(for: resize.window.windowID, bundleID: resize.bundleID)
        let rect = CGRect(x: window.minX, y: window.minY, width: window.width, height: window.height + height)
        if dragOutlinePanel == nil {
            let outline = NonActivatingFloatingPanel(
                contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            outline.allowsNotchAreaPlacement = true
            outline.animationBehavior = .none
            outline.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 4)
            outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            outline.backgroundColor = .clear
            outline.isOpaque = false
            outline.hasShadow = false
            outline.ignoresMouseEvents = true
            outline.contentView = WindowDragOutlineView(frame: CGRect(origin: .zero, size: rect.size))
            dragOutlinePanel = outline
        }
        guard let outline = dragOutlinePanel else { return }
        setPanelFrameFast(outline, to: rect)
        if !outline.isVisible { outline.orderFrontRegardless() }
    }

    private func focusBackgroundWindow(pid: pid_t, windowID: CGWindowID) {
        if let win = AccessibilityBridge.standardWindows(for: pid).first(where: { $0.windowID == windowID }) {
            AccessibilityBridge.focusWindow(win)
        } else if let targetApp = NSRunningApplication(processIdentifier: pid) {
            targetApp.unhide()
            targetApp.activate(options: [.activateAllWindows])
        }
        syncActiveWindow()
    }

    private func minimizeBackgroundWindow(pid: pid_t, windowID: CGWindowID) {
        if let win = AccessibilityBridge.standardWindows(for: pid).first(where: { $0.windowID == windowID }) {
            minimizeWindow(win)
        }
    }

    private func toggleMaximizeBackgroundWindow(pid: pid_t, windowID: CGWindowID, bundleID: String) {
        guard let win = AccessibilityBridge.standardWindows(for: pid).first(where: { $0.windowID == windowID }) else {
            return
        }
        AccessibilityBridge.focusWindow(win)
        snapManager.toggleMaximize(window: win, bundleID: bundleID)
        AccessibilityBridge.focusWindow(win)
        syncActiveWindow()
    }

    private func beginResize(
        of win: AXWindowInfo, frame: CGRect, screen: NSScreen?, bundleID: String,
        edge: WindowChromeGeometry.WindowResizeEdge, mouseAX: CGPoint, capabilities: WindowChromeCapabilities
    ) {
        let primaryHeight = AccessibilityBridge.primaryScreenHeight()
        let top = screen.map { primaryHeight - $0.shellWorkFrame.maxY } ?? 0
        let bottom = screen.map { primaryHeight - ($0.frame.minY + CGFloat(model.config.taskbarHeight)) }
        dragGeneration &+= 1
        activeWindowResize = ActiveWindowResize(
            window: AXWindowInfo(
                pid: win.pid, windowID: win.windowID, title: win.title, axFrame: frame,
                isMinimized: win.isMinimized, isFullScreen: win.isFullScreen, element: win.element
            ),
            bundleID: bundleID, edge: edge, startMouseAX: mouseAX, startWindowFrameAX: frame,
            minimumSize: capabilities.resizeMinimum(
                for: frame.size, isFileExplorer: bundleID == model.config.fileExplorerBundleID
            ),
            minWindowTopAX: top + snapManager.reservedHeight(for: win.windowID, bundleID: bundleID),
            maxWindowBottomAX: model.config.taskbarAutoHide ? nil : bottom
        )
        ChromeBarHostingView<WindowChromeBarView>.cursor(for: edge).set()
        snapManager.suppressGlobalDragMonitor = true
        snapDismissWork?.cancel()
        snapPanel?.orderOut(nil)
        setInteractionActive(true)
    }

    private func beginCaptionDrag(of win: AXWindowInfo, at locationAX: CGPoint) {
        guard let fastFrame = overlayFrame(for: win) else { return }
        if isExternalMouseDragging { stopFastDragSync() }
        if win.axFrame != fastFrame { followWindow(win, bounds: fastFrame) }
        let screen = AccessibilityBridge.screenContaining(axFrame: fastFrame) ?? NSScreen.main ?? NSScreen.screens.first
        let target = win.withFrame(fastFrame)
        dragTargetWindow = target
        dragReservedHeight = snapManager.reservedHeight(for: win.windowID, bundleID: currentBundleID)
        dragStartMouseAX = locationAX
        dragWasMaximized = state.capabilities.allowsMaximize && (screen.map { snapManager.shouldRestoreSizeOnDrag(target, on: $0) } ?? false)
        dragDidCrossThreshold = false
        dragGeneration &+= 1
        dragWindowSizeAX = fastFrame.size
        dragGrabOffsetAX = CGPoint(
            x: locationAX.x - fastFrame.minX,
            y: locationAX.y - fastFrame.minY
        )
        isDraggingTargetWindow = true
        prepareDragCapture(target)
        barHostingView?.resetResizeCursor()
        setInteractionActive(true)
        snapManager.suppressGlobalDragMonitor = true
        snapPanel?.orderOut(nil)
    }

    // After placement has finished, a new press takes precedence over a
    // cosmetic refresh. Never interrupt a pending AX position write.
    private func handleTapMouseDown(locationAX: CGPoint, clickCount: Int64) -> Bool {
        if dropTint != nil { cancelWindowDrag() }
        guard !isFinishingDragDrop else { return false }
        isBlockingNativeTitlebarDrag = false
        nativeClickOnly = false

        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let cocoaPt = NSPoint(x: locationAX.x, y: primaryH - locationAX.y)
        let hittingSnapPanel = snapPanel?.isVisible == true && snapPanel?.frame.contains(cocoaPt) == true

        // 0. 8-edge window resize across [bar ∪ window] BEFORE bar drag, native caption tracking, and external drag sync.
        if !hittingSnapPanel,
           canResizeCurrentWindow,
           let panel,
           panel.isVisible,
           let win = currentWindow,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier == win.pid,
           let bid = front.bundleIdentifier,
           bid != "com.apple.finder",
           model.config.usesExternalBar(for: bid) {
            let cachedBarCocoa = logicalBarFrameCocoa.width > 0 ? logicalBarFrameCocoa : panel.frame
            let cachedBarAX = WindowChromeGeometry.cocoaRectToAX(cachedBarCocoa, primaryScreenHeight: primaryH)
            let cachedCombinedAX = WindowChromeGeometry.combinedWindowAndBarAXFrame(
                windowAXFrame: win.axFrame,
                barAXFrame: cachedBarAX
            )
            let approxOuterEdge = WindowChromeGeometry.windowResizeEdge(
                atAXPoint: locationAX,
                combinedFrameAX: cachedCombinedAX,
                borderThickness: 12,
                outset: 8,
                cornerSize: 20,
                titleBarHeight: cachedBarAX.height,
                isTopClipped: false,
                isLeftClipped: state.isLeftEdgeClipped,
                isRightClipped: state.isRightEdgeClipped,
                isBottomClipped: false
            )
            if approxOuterEdge != nil {
                let fastFrame = AccessibilityBridge.liveWindowBounds(windowID: win.windowID) ?? win.axFrame
                let liveScreen = AccessibilityBridge.screenContaining(axFrame: fastFrame)
                    ?? NSScreen.main
                    ?? NSScreen.screens.first
                let barH = CGFloat(model.config.windowBarHeight)
                let liveLayout = liveScreen.flatMap {
                    WindowChromeGeometry.dockedBarLayout(
                        forAXWindowFrame: fastFrame,
                        primaryScreenHeight: primaryH,
                        screenFrameCocoa: $0.frame,
                        visibleFrameCocoa: $0.shellWorkFrame,
                        safeAreaTopInset: 0,
                        auxiliaryTopLeftWidth: $0.auxiliaryTopLeftArea?.width ?? 0,
                        auxiliaryTopRightWidth: $0.auxiliaryTopRightArea?.width ?? 0,
                        barHeight: barH,
                        taskbarHeight: CGFloat(model.config.taskbarHeight),
                        replacingTitleHeight: cachedWindowMeta[win.windowID]?.replaceableTitleHeight ?? 0,
                        maximizedCaptionHeight: snapManager.maximizedCaptionHeight(on: $0, bundleID: bid)
                    )
                }
                let liveBarCocoa = liveLayout?.frameCocoa ?? cachedBarCocoa
                let liveBarAX = WindowChromeGeometry.cocoaRectToAX(liveBarCocoa, primaryScreenHeight: primaryH)
                let liveWindowCocoa = WindowChromeGeometry.axRectToCocoa(fastFrame, primaryScreenHeight: primaryH)
                let liveLeftClipped = liveWindowCocoa.minX < liveBarCocoa.minX - 1.0
                let liveRightClipped = liveWindowCocoa.maxX > liveBarCocoa.maxX + 1.0
                let liveCombinedAX = WindowChromeGeometry.combinedWindowAndBarAXFrame(
                    windowAXFrame: fastFrame,
                    barAXFrame: liveBarAX
                )

                let detectedEdge = WindowChromeGeometry.windowResizeEdge(
                    atAXPoint: locationAX,
                    combinedFrameAX: liveCombinedAX,
                    titleBarHeight: liveBarAX.height,
                    isLeftClipped: liveLeftClipped,
                    isRightClipped: liveRightClipped,
                    isBottomClipped: false
                )

                if let edge = detectedEdge {
                    beginResize(of: win, frame: fastFrame, screen: liveScreen, bundleID: bid,
                                edge: edge, mouseAX: locationAX, capabilities: state.capabilities)
                    return true
                }
            }
        }

        // 1. Clicks inside our chrome bar (logical bar frame, 0pt overlap with app content)
        let activeBarHitRect = logicalBarFrameCocoa.width > 0 ? logicalBarFrameCocoa : (panel?.frame ?? .zero)
        if let panel, panel.isVisible,
           WindowChromeGeometry.cocoaRectToAX(activeBarHitRect, primaryScreenHeight: primaryH).contains(locationAX) {
            if let win = currentWindow,
               isPointInDragZone(NSPoint(x: cocoaPt.x, y: min(cocoaPt.y, activeBarHitRect.maxY - 0.5))) {
                if clickCount == 2 {
                    DispatchQueue.main.async { [weak self] in
                        self?.toggleMaximizeCurrentWindow()
                    }
                    return true
                }

                beginCaptionDrag(of: win, at: locationAX)
                return true
            }
            // Menu items & caption buttons on our bar handle their own clicks without launching external drag sync.
            return false
        }

        // The seam between the bar and native window is an interior edge.
        if !hittingSnapPanel, let panel, panel.isVisible, panel.frame.contains(cocoaPt) {
            isBlockingNativeTitlebarDrag = true
            return true
        }

        // 2. Clicks inside the foreground traffic-light mask are blocked completely.
        if trafficLightMaskPanel?.isVisible == true,
           trafficLightMaskPanel?.frame.contains(cocoaPt) == true {
            isBlockingNativeTitlebarDrag = true
            return true
        }

        // 2b. Clicks on the visible (unoccluded) portion of any background chrome bar
        let orderedBgBars = backgroundBars.values.sorted { $0.zOrderIndex < $1.zOrderIndex }
        for entry in orderedBgBars where entry.panel.isVisible && entry.axBarRect.contains(locationAX) {
            let localPt = CGPoint(x: locationAX.x - entry.axBarRect.minX, y: locationAX.y - entry.axBarRect.minY)
            let isOccludedAtPoint = entry.barState.occludedLocalRects.contains { $0.contains(localPt) }
            if isOccludedAtPoint {
                continue
            }
            let pid = entry.pid
            let wid = entry.windowID
            let bid = entry.bundleID
            let bar = entry.barState
            // An exposed corner on an inactive window is also a handle. It
            // must never activate Close just because the caption sits below it.
            if !hittingSnapPanel, bar.capabilities.allowsResize, !bar.isNotchDocked, !bar.isMaximized,
               let edge = WindowChromeGeometry.windowResizeEdge(
                   atAXPoint: locationAX, combinedFrameAX: entry.axWindowFrame.union(entry.axBarRect),
                   titleBarHeight: entry.axBarRect.height,
                   isLeftClipped: bar.isLeftEdgeClipped, isRightClipped: bar.isRightEdgeClipped
               ), edge == .topLeft || edge == .topRight || edge == .top {
                guard let meta = cachedWindowMeta[wid], meta.pid == pid, let element = meta.element,
                      let frame = AccessibilityBridge.liveWindowBounds(windowID: wid),
                      frame == entry.axWindowFrame else {
                    isBlockingNativeTitlebarDrag = true
                    DispatchQueue.main.async { [weak self] in self?.syncActiveWindow() }
                    return true
                }
                let target = AXWindowInfo(pid: pid, windowID: wid, title: meta.title, axFrame: frame,
                                          isMinimized: false, isFullScreen: false, element: element)
                beginResize(of: target, frame: frame, screen: AccessibilityBridge.screenContaining(axFrame: frame),
                            bundleID: bid, edge: edge, mouseAX: locationAX, capabilities: bar.capabilities)
                DispatchQueue.main.async { AccessibilityBridge.focusWindow(target) }
                return true
            }
            isBlockingNativeTitlebarDrag = true
            let button = entry.barState.capabilities.button(atDistanceFromRight: entry.axBarRect.maxX - locationAX.x)
            DispatchQueue.main.async { [weak self] in
                switch button {
                case .close: self?.requestClose(pid: pid, windowID: wid, bundleID: bid, requireFocus: false)
                case .maximize: self?.toggleMaximizeBackgroundWindow(pid: pid, windowID: wid, bundleID: bid)
                case .minimize: self?.minimizeBackgroundWindow(pid: pid, windowID: wid)
                case nil:
                    guard let self else { return }
                    self.focusBackgroundWindow(pid: pid, windowID: wid)
                    // Preserve the first drag on a previously inactive caption.
                    guard self.isBlockingNativeTitlebarDrag,
                          let win = self.currentWindow, win.windowID == wid, win.pid == pid,
                          CGEventSource.buttonState(.hidSystemState, button: .left) else { return }
                    self.isBlockingNativeTitlebarDrag = false
                    self.beginCaptionDrag(of: win, at: locationAX)
                }
            }
            return true
        }

        // 3. Clicks inside a background window's traffic-light mask focus that window without starting an OS drag.
        if let (bgWID, entry) = backgroundMasks.first(where: { _, mask in
            guard mask.panel.isVisible, mask.axRect.contains(locationAX) else { return false }
            let local = CGPoint(x: locationAX.x - mask.axRect.minX, y: locationAX.y - mask.axRect.minY)
            return !mask.view.occludedLocalRects.contains { $0.contains(local) }
        }) {
            isBlockingNativeTitlebarDrag = true
            let pid = entry.pid
            DispatchQueue.main.async { [weak self] in
                self?.focusBackgroundWindow(pid: pid, windowID: bgWID)
            }
            return true
        }

        // 4. Fast path for ordinary body clicks strictly inside focused window content (zero CGWindowList / AX IPC / timers).
        if let win = currentWindow {
            let f = win.axFrame
            if locationAX.x > f.minX + 10
                && locationAX.x < f.maxX - 10
                && locationAX.y > f.minY + 62
                && locationAX.y < f.maxY - 10 {
                return false
            }
        }

        let hittingShellWindow = NSApp.windows.contains { win in
            win !== panel
                && win !== cornerSkirtPanel
                && win !== trafficLightMaskPanel
                && win !== dragOutlinePanel
                && !backgroundMasks.values.contains(where: { $0.panel === win })
                && win.isVisible
                && !win.ignoresMouseEvents
                && win.frame.contains(cocoaPt)
                && (win.contentView?.hitTest(win.convertPoint(fromScreen: cocoaPt)) != nil)
        }

        // Only intercept a window with its own visible shell frame, and only
        // when Window Server says that window is foremost under this point.
        if !hittingShellWindow, model.config.showWindowChromeBar,
           let snap = AccessibilityBridge.onScreenNormalWindows().first(where: {
               $0.pid != getpid() && $0.axBounds.contains(locationAX)
           }) {
            let id = snap.windowID
            let focused = currentWindow?.windowID == id && currentWindow?.pid == snap.pid && panel?.isVisible == true
            let background = backgroundBars[id]
            let covered = focused || (background?.pid == snap.pid && background?.panel.isVisible == true)
            if !covered, NSRunningApplication(processIdentifier: snap.pid)?.bundleIdentifier == model.config.fileExplorerBundleID {
                explorerCaptionPress = WindowChromeGeometry.isInNativeTitlebarBand(
                    axPoint: locationAX, windowAXFrame: snap.axBounds, titlebarHeight: 40, resizeBorder: 5
                )
            }
            let meta = cachedWindowMeta[id]
            switch NativeTitlebar.press(at: locationAX, window: snap.axBounds, covered: covered,
                                       replacedHeight: meta?.replaceableTitleHeight ?? 0,
                                       lights: meta?.trafficLightRelOffset, hit: {
                AccessibilityBridge.classifyTitlebarHit(atAXPoint: locationAX, pid: snap.pid)
            }) {
            case .block:
                isBlockingNativeTitlebarDrag = true
                if !focused {
                    DispatchQueue.main.async { [weak self] in
                        self?.focusBackgroundWindow(pid: snap.pid, windowID: id)
                    }
                }
                return true
            case .clickOnly:
                nativeClickOnly = true
                return false
            case .passThrough:
                break
            }
        }

        // 6. Start external drag sync only when resizing near focused window edges.
        if let win = currentWindow {
            let f = win.axFrame
            let nearEdge = abs(locationAX.x - f.minX) <= 10
                || abs(locationAX.x - f.maxX) <= 10
                || abs(locationAX.y - f.minY) <= 10
                || abs(locationAX.y - f.maxY) <= 10
            if nearEdge {
                startExternalFollow()
            }
        }
        return false
    }

    private func handleTapMouseDragged(locationAX: CGPoint) -> Bool {
        if isBlockingNativeTitlebarDrag || nativeClickOnly { return true }

        if var resize = activeWindowResize {
            let dx = locationAX.x - resize.startMouseAX.x
            let dy = locationAX.y - resize.startMouseAX.y
            ChromeBarHostingView<WindowChromeBarView>.cursor(for: resize.edge).set()

            if !resize.didCrossThreshold {
                guard hypot(dx, dy) >= 2 else { return true }
                resize.didCrossThreshold = true
                activeWindowResize = resize
            }
            showDragOutline(for: resize.frame(at: locationAX))
            return true
        }

        guard isDraggingTargetWindow, let win = dragTargetWindow else { return false }
        if !dragDidCrossThreshold {
            guard hypot(locationAX.x - dragStartMouseAX.x, locationAX.y - dragStartMouseAX.y) >= 3 else {
                return true
            }
            dragDidCrossThreshold = true
            if dragWasMaximized, let screen = AccessibilityBridge.screenContaining(axFrame: win.axFrame) ?? NSScreen.main {
                dragWindowSizeAX = snapManager.restoreSizeForDrag(window: win, bundleID: currentBundleID, on: screen)
                dragGrabOffsetAX = WindowChromeGeometry.restoredGrip(
                    at: dragStartMouseAX, window: win.axFrame,
                    captionTop: AccessibilityBridge.primaryScreenHeight() - logicalBarFrameCocoa.maxY,
                    restoredWidth: dragWindowSizeAX.width, reservedHeight: dragReservedHeight
                )
            }
            startCaptionMotion(win)
        }
        latestDragPoint = locationAX
        updateCaptionMotion(win)
        return true
    }

    private func clearDragCapture() {
        dragCapture?.task.cancel()
        dragCapture = nil
    }

    // Prepare only on the draggable part of a caption. Discard the short-lived
    // images even if the user just moves across it without pressing.
    private func prepareDragCapture(_ win: AXWindowInfo) {
        guard mouseDragTap != nil, let panel, panel.isVisible, !snipOwnsPress,
              let screen = panel.screen, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { clearDragCapture(); return }
        let height = AccessibilityBridge.primaryScreenHeight()
        let bar = WindowChromeGeometry.cocoaRectToAX(logicalBarFrameCocoa, primaryScreenHeight: height)
        let source = bar.union(win.axFrame)
        if let lights = cachedWindowMeta[win.windowID]?.trafficLightRelOffset {
            let rect = lights.offsetBy(dx: win.axFrame.minX, dy: win.axFrame.minY)
            if !bar.contains(rect), trafficLightMaskPanel?.isVisible != true { clearDragCapture(); return }
        }
        let windows = [panel, cornerSkirtPanel, trafficLightMaskPanel].compactMap { $0 }.filter(\.isVisible)
        let request = WindowDragCapture.Request(windowID: win.windowID, owner: win.pid,
            nativeAX: win.axFrame, sourceAX: source,
            overlayIDs: Set(windows.map { CGWindowID($0.windowNumber) }), displayID: id, primaryHeight: height,
            captionID: CGWindowID(panel.windowNumber), caption: bar, buttonsWidth: state.capabilities.captionWidth)
        let now = ContinuousClock.now
        if let old = dragCapture, old.request == request, old.start.duration(to: now) < .milliseconds(450) {
            return
        }
        clearDragCapture()
        let task = Task(priority: .userInitiated) { await WindowDragCapture.capture(request) }
        dragCapture = (request, now, task)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.dragCapture?.start == now, !self.isDraggingTargetWindow else { return }
            self.clearDragCapture()
        }
    }

    private func startCaptionMotion(_ win: AXWindowInfo) {
        guard let capture = dragCapture else { startLiveMove(win); return }
        let generation = dragGeneration
        waitingForCapture = true
        // A clipped window needs independent copies of its panels and a
        // background for each intersecting display. Hover starts these early.
        let timeout: Duration = .milliseconds(capture.request.clipped ? 340 : 170)
        // A denied or slow capture must not stall the event tap. Only one
        // of these completions can claim the gesture.
        Task { [weak self] in
            let image = await capture.task.value
            self?.finishPreparingMotion(image, win: win, generation: generation)
        }
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finishPreparingMotion(nil, win: win, generation: generation)
        }
    }

    private func finishPreparingMotion(_ image: WindowDragCapture?, win: AXWindowInfo, generation: UInt64) {
        guard generation == dragGeneration, isDraggingTargetWindow, waitingForCapture,
              dragTargetWindow?.windowID == win.windowID else { return }
        waitingForCapture = false
        clearDragCapture()
        guard let actual = overlayFrame(for: win) else { cancelWindowDrag(); return }
        guard let image, actual == win.axFrame,
              image.source.width >= dragWindowSizeAX.width,
              image.source.height >= dragWindowSizeAX.height + dragReservedHeight else {
            startLiveMove(win)
            updateCaptionMotion(win)
            return
        }
        let target = moveTarget(at: latestDragPoint, previewFor: win.windowID)
        let presentation = WindowDragPresentation(image)
        dragPresentation = presentation
        floatingPlacement = nil
        let frame = dragSurfaceFrame(for: target)
        let sidebarMask: CGRect?
        if currentBundleID == "com.apple.systempreferences", let meta = cachedWindowMeta[win.windowID],
           meta.pid == win.pid, !meta.capabilities.isDialog, trafficLightMaskPanel?.isVisible == true {
            // The preview includes both the native window and the caption
            // above it. Convert native offsets to top-left image coordinates.
            sidebarMask = meta.trafficLightRelOffset?.offsetBy(
                dx: 0, dy: image.source.height - win.axFrame.height
            )
        } else {
            sidebarMask = nil
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        presentation.present(windowID: win.windowID, frame: frame, captionHeight: logicalBarFrameCocoa.height,
                             buttonsWidth: state.capabilities.captionWidth,
                             hiddenTitleHeight: image.source.height - win.axFrame.height - dragReservedHeight,
                             sidebarMask: sidebarMask)
        // The source is covered. Unclip all previously hidden background
        // controls once. The moving panel itself occludes them from now on.
        updateBackgroundMaskOcclusionInMemory(
            previous: WindowChromeGeometry.cocoaRectToAX(image.source, primaryScreenHeight: AccessibilityBridge.primaryScreenHeight()),
            draggedWindowAXFrame: .zero, draggedBarAXRect: nil
        )
        panel?.orderOut(nil)
        cornerSkirtPanel?.orderOut(nil)
        trafficLightMaskPanel?.orderOut(nil)
        snapManager.setMovingSurfaceVisible(true)
        CATransaction.commit()
    }

    private func dragSurfaceFrame(for target: CGRect) -> CGRect {
        var frame = WindowChromeGeometry.axRectToCocoa(target, primaryScreenHeight: AccessibilityBridge.primaryScreenHeight())
        frame.size.height += dragReservedHeight
        return frame
    }

    private func startLiveMove(_ win: AXWindowInfo) {
        liveMove = LiveWindowMove(frame: win.axFrame, write: { target, restore in
            AccessibilityBridge.moveDuringDrag(win, target: target, restore: restore)
        }, update: { [weak self] accepted in
            guard let self, let current = self.currentWindow,
                  current.windowID == win.windowID, current.pid == win.pid,
                  self.dragTargetWindow?.windowID == win.windowID,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid else { return }
            // The worker already validated this sample's owner and visibility.
            self.followWindow(current, bounds: accepted)
        })
        startFastDragSyncTimer()
    }

    private func updateCaptionMotion(_ win: AXWindowInfo) {
        let locationAX = latestDragPoint
        if let dragPresentation {
            let target = moveTarget(at: locationAX, previewFor: win.windowID)
            dragPresentation.move(to: dragSurfaceFrame(for: target).origin)
            return
        }
        liveMove?.request { [weak self] in
            guard let self, self.dragTargetWindow?.windowID == win.windowID else { return nil }
            return self.moveTarget(at: locationAX, previewFor: win.windowID)
        }
    }

    private func mouseCocoa(at locationAX: CGPoint) -> NSPoint {
        NSPoint(x: locationAX.x, y: AccessibilityBridge.primaryScreenHeight() - locationAX.y)
    }

    private func moveTarget(at locationAX: CGPoint, previewFor windowID: CGWindowID) -> CGRect {
        let primaryHeight = AccessibilityBridge.primaryScreenHeight()
        let point = CGPoint(x: locationAX.x, y: primaryHeight - locationAX.y)
        let screen = snapManager.screenForMouse(point)
        var screenTop: CGFloat = 0
        if let screen {
            let frame = screen.frame, visible = screen.shellWorkFrame
            screenTop = primaryHeight - visible.maxY
            // Avoid another screen and work-area lookup for interior motion.
            if state.capabilities.allowsMaximize,
               WindowChromeGeometry.dragSnapZone(forMouseCocoa: point, screenFrameCocoa: frame,
                                                  visibleFrameCocoa: visible) != nil {
                snapManager.updateDragPreview(mouseLocationCocoa: point, windowID: windowID, bundleID: currentBundleID)
            } else {
                snapManager.cancelDragPreview()
            }
        }
        return CGRect(
            x: (locationAX.x - dragGrabOffsetAX.x).rounded(),
            y: max(screenTop + dragReservedHeight, (locationAX.y - dragGrabOffsetAX.y).rounded()),
            width: dragWindowSizeAX.width, height: dragWindowSizeAX.height
        )
    }

    private func cancelWindowDrag() {
        dragGeneration &+= 1
        // Don't let a late preview read delay the first unobstructed read.
        dropTint?.interruptCapture()
        dropTint = nil
        clearDragCapture()
        waitingForCapture = false
        dragPresentation?.dismiss()
        dragPresentation = nil
        snapManager.setMovingSurfaceVisible(false)
        liveMove?.cancel()
        liveMove = nil
        stopFastDragSync()
        if activeWindowResize != nil { NSCursor.arrow.set() }
        activeWindowResize = nil
        isFinishingDragDrop = false
        isDraggingTargetWindow = false
        dragDidCrossThreshold = false
        dragTargetWindow = nil
        dragOutlinePanel?.orderOut(nil)
        snapManager.suppressGlobalDragMonitor = false
        snapManager.cancelDragPreview()
        setInteractionActive(false)
    }

    private func handleTapMouseUp(locationAX: CGPoint) -> Bool {
        nativeClickOnly = false
        if isBlockingNativeTitlebarDrag {
            isBlockingNativeTitlebarDrag = false
            return true
        }
        if isExternalMouseDragging {
            stopFastDragSync()
            DispatchQueue.main.async { [weak self] in self?.syncActiveWindow() }
            return false
        }

        let resize = activeWindowResize
        guard let win = resize?.window ?? dragTargetWindow else { return false }
        guard resize?.didCrossThreshold ?? dragDidCrossThreshold else {
            cancelWindowDrag()
            return true
        }

        // The last drag event may still be coalesced behind a slow AX write.
        // Resolve the release position and snap zone before retiring the worker.
        let target = resize?.frame(at: locationAX) ?? moveTarget(at: locationAX, previewFor: win.windowID)
        dragPresentation?.move(to: dragSurfaceFrame(for: target).origin)
        let bundleID = resize?.bundleID ?? currentBundleID
        let canSnap = resize == nil && state.capabilities.allowsMaximize
        let preview = snapManager.takeDragPreview(at: mouseCocoa(at: locationAX), windowID: win.windowID)
        dragOutlinePanel?.orderOut(nil)
        let clearRestore = resize != nil || dragWasMaximized
        let generation = dragGeneration
        if resize != nil {
            barHostingView?.resetResizeCursor()
            NSCursor.arrow.set()
        }
        activeWindowResize = nil
        dragTargetWindow = nil
        isDraggingTargetWindow = false
        isFinishingDragDrop = true

        // Drain a position already sent to the app before a snap or final
        // placement. Retain the original frame for Restore after snapping.
        let move = liveMove
        move?.cancel()
        Task { @MainActor [weak self] in
            let lastFrame = await move?.finish()
            guard let self, self.dragGeneration == generation else { return }
            defer {
                if self.dragGeneration == generation {
                    self.cancelWindowDrag()
                    self.syncActiveWindow()
                }
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid,
                  self.overlayFrame(for: win) != nil else { return }
            let accepted = move == nil ? win.axFrame :
                (AccessibilityBridge.liveWindowBounds(windowID: win.windowID) ?? lastFrame ?? win.axFrame)
            var expected = target
            if canSnap, let preview {
                expected = self.snapManager.applySnapZone(preview.zone, to: win, bundleID: bundleID,
                    screen: preview.screen, currentFrame: accepted) ?? accepted
            } else {
                if clearRestore { self.snapManager.clearSavedRestoreFrame(for: win, bundleID: bundleID) }
                var destination = target
                if move != nil && accepted.size != win.axFrame.size { destination.size = accepted.size }
                if let move, destination.size == accepted.size {
                    if move.needsFinalPosition(destination.origin, observed: accepted.origin) {
                        let origin = destination.origin
                        await Task.detached(priority: .userInitiated) {
                            _ = AccessibilityBridge.setPosition(win.element, origin: origin, timeout: 0.04)
                        }.value
                    }
                } else {
                    AccessibilityBridge.applyWindowChange(win.withFrame(accepted), to: destination, resizeEdge: resize?.edge)
                }
            }
            if self.dragPresentation != nil {
                // Keep the preview until Window Server publishes the drop.
                // Restore all three real panels before removing the preview.
                var handoff = WindowDropHandoff(start: win.axFrame, destination: expected)
                while self.dragGeneration == generation, self.currentWindow?.windowID == win.windowID,
                      let frame = self.overlayFrame(for: win) {
                    if handoff.ready(at: frame) {
                        self.followWindow(win, bounds: frame)
                        self.panel?.displayIfNeeded()
                        // System Settings composites its sidebar against the
                        // new desktop. Keep the matching preview visible until
                        // its replacement is painted, with a bounded wait.
                        if let samples = self.dropTint {
                            let deadline = ContinuousClock.now.advanced(by: .milliseconds(160))
                            while samples.isSamplingDrop, ContinuousClock.now < deadline,
                                  self.dragGeneration == generation,
                                  !CGEventSource.buttonState(.hidSystemState, button: .left) {
                                try? await Task.sleep(for: .milliseconds(4))
                            }
                        }
                        guard self.dragGeneration == generation else { return }
                        self.trafficLightMaskPanel?.displayIfNeeded()
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            } else if self.dragGeneration == generation, self.currentWindow?.windowID == win.windowID {
                self.syncOverlayPositionsFromWindowServer()
            }
        }
        return true
    }

    private func startExternalFollow() {
        isExternalMouseDragging = true
        setInteractionActive(true)
        startFastDragSyncTimer()
    }

    private func stopFastDragSync() {
        if isExternalMouseDragging {
            if let id = currentWindow?.windowID { cachedWindowMeta[id]?.checkedAt = 0 }
            setInteractionActive(false)
        }
        isExternalMouseDragging = false
        fastDragSyncTimer?.invalidate()
        fastDragSyncTimer = nil
    }

    private func startFastDragSyncTimer() {
        guard fastDragSyncTimer == nil else { return }
        // A successful AX write can return before Window Server displays it.
        // Keep following even when the pointer pauses and no new write arrives.
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isExternalMouseDragging || self.liveMove != nil else { return }
                if let move = self.liveMove, !move.needsWindowSample() { return }
                self.syncOverlayPositionsFromWindowServer()
            }
        }
        fastDragSyncTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // When the session tap is unavailable, use the same absolute grab point
    // and coalesced writer. Never wait for another app in an AppKit mouse loop.
    private func handleAppKitDrag(_ event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        let point = event.cgEvent?.location ?? CGPoint(x: mouse.x, y: AccessibilityBridge.primaryScreenHeight() - mouse.y)
        switch event.type {
        case .leftMouseDown:
            if dropTint != nil { cancelWindowDrag() }
            guard !isFinishingDragDrop, !isDraggingTargetWindow, let win = currentWindow else { return }
            beginCaptionDrag(of: win, at: point)
        case .leftMouseDragged where isDraggingTargetWindow:
            _ = handleTapMouseDragged(locationAX: point)
        case .leftMouseUp where isDraggingTargetWindow:
            onTitleDragEnded?(point)
            _ = handleTapMouseUp(locationAX: point)
        default: break
        }
    }

    // MARK: - Live Mirrored App Menus

    private func openMirroredMenu(item: MirroredMenuItem, anchorView: NSView) {
        let children = AccessibilityBridge.readMenuChildren(of: item.element, maxDepth: 2)
        if children.isEmpty {
            AccessibilityBridge.performPress(item.element)
            return
        }
        let menu = AccessibilityBridge.buildNSMenu(from: children, target: self, action: #selector(handleMirroredMenuAction(_:)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchorView)
    }

    private func openOverflowMenus(items: [MirroredMenuItem], anchorView: NSView) {
        let menu = NSMenu()
        for item in items {
            let sub = AccessibilityBridge.readMenuChildren(of: item.element, maxDepth: 2)
            let mi = NSMenuItem(title: item.title, action: sub.isEmpty ? #selector(handleMirroredMenuAction(_:)) : nil, keyEquivalent: "")
            mi.target = sub.isEmpty ? self : nil
            mi.representedObject = item.element
            if !sub.isEmpty {
                mi.submenu = AccessibilityBridge.buildNSMenu(from: sub, target: self, action: #selector(handleMirroredMenuAction(_:)))
            }
            menu.addItem(mi)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchorView)
    }

    @objc private func handleMirroredMenuAction(_ sender: NSMenuItem) {
        guard let el = sender.representedObject else { return }
        let axEl = el as! AXUIElement
        AccessibilityBridge.performPress(axEl)
    }

    // MARK: - Snap Layouts Hover Picker

    private func handleMaximizeHover(hovering: Bool, anchorRect: NSRect) {
        snapDismissWork?.cancel()
        if hovering {
            let work = DispatchWorkItem { [weak self] in
                self?.showSnapLayoutsPicker(anchorScreenRect: anchorRect)
            }
            snapDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
        } else {
            let work = DispatchWorkItem { [weak self] in
                self?.snapPanel?.orderOut(nil)
            }
            snapDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    private func showSnapLayoutsPicker(anchorScreenRect: NSRect) {
        guard state.capabilities.allowsMaximize, panel?.isVisible == true else { return }
        if snapPanel == nil {
            let p = NonActivatingFloatingPanel(
                contentRect: NSRect(x: 0, y: 0, width: 236, height: 122),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.minSize = .zero
            let snapHosting = NSHostingView(rootView: SnapLayoutsPopoverView(
                onSelect: { [weak self] zone in
                    self?.applySnapZone(zone)
                },
                onHoverInside: { [weak self] inside in
                    self?.snapDismissWork?.cancel()
                    if !inside {
                        let w = DispatchWorkItem { [weak self] in
                            self?.snapPanel?.orderOut(nil)
                        }
                        self?.snapDismissWork = w
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
                    }
                }
            ))
            snapHosting.sizingOptions = []
            p.contentView = snapHosting
            snapPanel = p
        }

        let origin = NSPoint(
            x: anchorScreenRect.maxX - 236,
            y: anchorScreenRect.minY - 126
        )
        snapPanel?.setFrameOrigin(origin)
        snapPanel?.orderFrontRegardless()
    }
}

private struct WindowChromeBarView: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: WindowChromeBarState
    let onMenuClick: (MirroredMenuItem, NSView) -> Void
    let onOverflowMenusClick: ([MirroredMenuItem], NSView) -> Void
    let onDragZoneReady: (NSView) -> Void
    let onLeftDragZoneReady: (NSView) -> Void
    let onDragEvent: (NSEvent) -> Void
    let onDoubleClickTitle: () -> Void
    let onMinimize: () -> Void
    let onMaximize: () -> Void
    let onClose: () -> Void
    let onHoverMaximize: (Bool, NSRect) -> Void

    private var appearance: ChromeBarAppearance {
        ChromeBarAppearance(colorScheme, notch: state.isNotchDocked)
    }

    var body: some View {
        let barHeight = state.barHeight
        let topRadius: CGFloat = (state.isNotchDocked || state.isMaximized) ? 0 : ChromeBarAppearance.floatingTopCornerRadius
        let roundLeft = !state.isLeftEdgeClipped
        let roundRight = !state.isRightEdgeClipped
        let barShape = UnevenRoundedRectangle(
            topLeadingRadius: roundLeft ? topRadius : 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: roundRight ? topRadius : 0,
            style: .continuous
        )

        let menuTitles = state.menuItems.map(\.title)
        let notchVisibleMenus = WindowChromeGeometry.visibleMenuCount(
            forMenuTitles: menuTitles,
            barWidth: state.leftNotchWidth,
            maxVisibleMenus: 6,
            leadingReservedWidth: 27,
            trailingReservedWidth: 0,
            minTitleWidth: 56
        )
        let floatingVisibleMenus = WindowChromeGeometry.visibleMenuCount(
            forMenuTitles: menuTitles,
            barWidth: state.barWidth,
            maxVisibleMenus: 7,
            trailingReservedWidth: state.capabilities.captionWidth
        )

        Group {
            if state.isNotchDocked {
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        menuStrip(visibleCount: notchVisibleMenus)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                        ChromeTitleDragArea(
                            title: "",
                            titleColor: appearance.titleForeground,
                            onViewReady: onLeftDragZoneReady,
                            onDragEvent: onDragEvent,
                            onDoubleClick: onDoubleClickTitle
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(0)
                    }
                    .frame(width: state.leftNotchWidth)
                    .frame(maxHeight: .infinity)

                    Color.black
                        .frame(width: state.notchWidth)
                        .frame(maxHeight: .infinity)

                    HStack(spacing: 0) {
                        ChromeTitleDragArea(
                            title: state.windowTitle,
                            titleColor: appearance.titleForeground,
                            onViewReady: onDragZoneReady,
                            onDragEvent: onDragEvent,
                            onDoubleClick: onDoubleClickTitle
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(0)

                        captionButtons(height: barHeight)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                    }
                    .frame(width: state.rightNotchWidth)
                    .frame(maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 0) {
                    menuStrip(visibleCount: floatingVisibleMenus)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)

                    ChromeTitleDragArea(
                        title: state.windowTitle,
                        titleColor: appearance.titleForeground,
                        onViewReady: onDragZoneReady,
                        onDragEvent: onDragEvent,
                        onDoubleClick: onDoubleClickTitle
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(0)

                    captionButtons(height: barHeight)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: barHeight)
        .background(appearance.fill(active: true))
        .overlay(alignment: .bottom) {
            Rectangle()
                .frame(height: 0.5)
                .foregroundStyle(appearance.divider)
                .allowsHitTesting(false)
        }
        .overlay {
            if !state.isNotchDocked {
                barShape
                    .strokeBorder(appearance.outerBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .clipShape(barShape)
        .frame(width: state.barWidth, height: barHeight)
        .padding(.leading, state.trackingOffset.x)
        .padding(.top, state.trackingOffset.y)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func menuStrip(visibleCount: Int) -> some View {
        HStack(spacing: 4) {
            if let icon = state.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .padding(.leading, 8)
            }

            let visibleMenus = Array(state.menuItems.prefix(visibleCount))
            let overflowMenus = Array(state.menuItems.dropFirst(visibleCount))

            ForEach(Array(visibleMenus.enumerated()), id: \.offset) { _, item in
                MenuAnchorButton(title: item.title, appearance: appearance) { anchorView in
                    onMenuClick(item, anchorView)
                }
            }

            if !overflowMenus.isEmpty {
                MenuAnchorButton(title: "•••", appearance: appearance) { anchorView in
                    onOverflowMenusClick(overflowMenus, anchorView)
                }
            }
        }
    }

    private func captionButtons(height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(state.capabilities.buttons, id: \.self) { button in
                CaptionButton(
                    button: button,
                    appearance: appearance,
                    isMaximized: state.isMaximized,
                    isHoveringResizeEdge: state.isHoveringResizeEdge,
                    height: height,
                    action: button == .close ? onClose : (button == .minimize ? onMinimize : onMaximize),
                    onHoverWithScreenRect: button == .maximize ? onHoverMaximize : nil
                )
            }
        }
    }
}

private extension WindowCaptionButton {
    func label(maximized: Bool) -> String {
        switch self {
        case .minimize: "Minimize"
        case .maximize: maximized ? "Restore" : "Maximize"
        case .close: "Close"
        }
    }
}

/// The same ten-point strokes as Explorer, including the overlapping restore squares.
private struct CaptionGlyph: View {
    let button: WindowCaptionButton
    let isMaximized: Bool

    var body: some View {
        Path { path in
            switch button {
            case .minimize:
                path.move(to: CGPoint(x: 0, y: 5.5))
                path.addLine(to: CGPoint(x: 10, y: 5.5))
            case .maximize where isMaximized:
                path.addRect(CGRect(x: 0.5, y: 2.5, width: 7, height: 7))
                path.move(to: CGPoint(x: 2.5, y: 2.5))
                path.addLines([CGPoint(x: 2.5, y: 0.5), CGPoint(x: 9.5, y: 0.5),
                               CGPoint(x: 9.5, y: 7.5), CGPoint(x: 7.5, y: 7.5)])
            case .maximize:
                path.addRoundedRect(in: CGRect(x: 0.5, y: 0.5, width: 9, height: 9),
                                    cornerSize: CGSize(width: 1, height: 1))
            case .close:
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 10, y: 10))
                path.move(to: CGPoint(x: 10, y: 0))
                path.addLine(to: CGPoint(x: 0, y: 10))
            }
        }
        .stroke(lineWidth: 1)
        .frame(width: 10, height: 10)
    }
}

private struct CaptionGlyphs: View {
    let capabilities: WindowChromeCapabilities
    let height: CGFloat
    var isMaximized = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(capabilities.buttons, id: \.self) { button in
                CaptionGlyph(button: button, isMaximized: isMaximized)
                    .frame(width: WindowChromeCapabilities.buttonWidth, height: height)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct CornerSkirtOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: CornerSkirtState

    var body: some View {
        let appearance = ChromeBarAppearance(colorScheme)
        let roundLeft = !state.isLeftEdgeClipped
        let roundRight = !state.isRightEdgeClipped
        let shape = CornerSkirtCutoutShape(
            innerCornerRadius: ChromeBarAppearance.windowInnerCornerRadius,
            topRimOverlap: ChromeBarAppearance.topRimOverlap,
            edgeRimInset: ChromeBarAppearance.edgeRimInset,
            roundTopLeft: roundLeft,
            roundTopRight: roundRight
        )
        appearance.fill(active: true)
            .overlay(alignment: .leading) {
                if roundLeft {
                    Rectangle()
                        .fill(appearance.outerBorder)
                        .frame(width: 0.75)
                }
            }
            .overlay(alignment: .trailing) {
                if roundRight {
                    Rectangle()
                        .fill(appearance.outerBorder)
                        .frame(width: 0.75)
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
    }
}

private struct BackgroundChromeBarView: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: BackgroundChromeBarState

    var body: some View {
        let appearance = ChromeBarAppearance(colorScheme, notch: state.isNotchDocked)
        let barHeight = state.barHeight
        let skirtHeight = state.isNotchDocked ? 0 : state.cornerSkirtHeight
        let topRadius: CGFloat = (state.isNotchDocked || state.isMaximized) ? 0 : ChromeBarAppearance.floatingTopCornerRadius
        let roundLeft = !state.isLeftEdgeClipped
        let roundRight = !state.isRightEdgeClipped
        let cap = FloatingChromeCapShape(
            barHeight: barHeight,
            topCornerRadius: topRadius,
            innerCornerRadius: ChromeBarAppearance.windowInnerCornerRadius,
            skirtHeight: skirtHeight,
            roundTopLeft: roundLeft,
            roundTopRight: roundRight
        )

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    if let icon = state.appIcon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 16, height: 16)
                            .opacity(0.72)
                            .padding(.leading, 8)
                    }

                    if state.isNotchDocked {
                        Spacer(minLength: 0)
                            .frame(width: max(0, state.leftNotchWidth + state.notchWidth - 28))
                    }
                    Spacer(minLength: 8)

                    Text(state.windowTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(appearance.inactiveForeground)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                CaptionGlyphs(capabilities: state.capabilities, height: barHeight, isMaximized: state.isMaximized)
                    .foregroundStyle(appearance.inactiveForeground)
            }
            .frame(height: barHeight)

            if skirtHeight > 0.5 {
                Color.clear
                    .frame(height: skirtHeight)
            }
        }
        .frame(height: barHeight + skirtHeight, alignment: .top)
        .background(appearance.fill(active: false))
        .overlay(alignment: .top) {
            if !state.isNotchDocked {
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundStyle(appearance.divider)
                    .offset(y: barHeight - 0.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if !state.isNotchDocked {
                UnevenRoundedRectangle(
                    topLeadingRadius: roundLeft ? topRadius : 0,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: roundRight ? topRadius : 0,
                    style: .continuous
                )
                .strokeBorder(appearance.divider, lineWidth: 0.75)
                .allowsHitTesting(false)
            }
        }
        // Clip the whole cap, including its 1.5-point rim, behind other windows.
        // Redrawing the curved rim in an even-odd mask leaves a hairline at 1x.
        .clipShape(cap)
        .clipShape(OccludedBarMaskShape(occludedLocalRects: state.occludedLocalRects),
                   style: FillStyle(antialiased: false))
    }

}

private final class WindowDragOutlineView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = ChromeBarAppearance.floatingTopCornerRadius
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.045).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }
}

private struct MenuAnchorButton: View {
    let title: String
    let appearance: ChromeBarAppearance
    let onPress: (NSView) -> Void
    @State private var hovered = false
    @State private var anchorNSView: NSView?

    var body: some View {
        Button {
            if let anchorNSView {
                onPress(anchorNSView)
            }
        } label: {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(appearance.foreground)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hovered ? appearance.hoverFill : .clear)
                )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .background(AnchorViewFinder(viewRef: $anchorNSView))
        .onHover { hovered = $0 }
    }
}

private struct AnchorViewFinder: NSViewRepresentable {
    @Binding var viewRef: NSView?

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            viewRef = v
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct CaptionButton: View {
    let button: WindowCaptionButton
    let appearance: ChromeBarAppearance
    let isMaximized: Bool
    let isHoveringResizeEdge: Bool
    let height: CGFloat
    let action: () -> Void
    var onHoverWithScreenRect: ((Bool, NSRect) -> Void)?

    @State private var pointerInside = false
    private var hovered: Bool { pointerInside && !isHoveringResizeEdge }
    @State private var hostView: NSView?

    var body: some View {
        Button(action: action) {
            CaptionGlyph(button: button, isMaximized: isMaximized)
                .foregroundStyle(hovered && button == .close ? .white : appearance.foreground)
                .frame(width: WindowChromeCapabilities.buttonWidth, height: height)
                .background(hovered ? (button == .close ? appearance.closeHoverFill : appearance.hoverFill) : .clear)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(button.label(maximized: isMaximized))
        .buttonStyle(.plain)
        .background(AnchorViewFinder(viewRef: $hostView))
        .onHover { pointerInside = $0 }
        .onChange(of: hovered) { _, isHovering in
            if let onHoverWithScreenRect, let hostView, let win = hostView.window {
                let rectInWin = hostView.convert(hostView.bounds, to: nil)
                let screenRect = win.convertToScreen(rectInWin)
                onHoverWithScreenRect(isHovering, screenRect)
            }
        }
    }
}

private struct ChromeTitleDragArea: NSViewRepresentable {
    let title: String
    let titleColor: NSColor
    let onViewReady: (NSView) -> Void
    let onDragEvent: (NSEvent) -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> TitleDragNSView {
        let v = TitleDragNSView()
        v.onDragEvent = onDragEvent
        v.onDoubleClick = onDoubleClick
        v.setTitle(title, color: titleColor)
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateNSView(_ nsView: TitleDragNSView, context: Context) {
        nsView.setTitle(title, color: titleColor)
        nsView.onDragEvent = onDragEvent
        nsView.onDoubleClick = onDoubleClick
        onViewReady(nsView)
    }
}

private final class TitleDragNSView: NSView {
    func setTitle(_ title: String, color: NSColor) {
        if label.stringValue != title { label.stringValue = title }
        if label.textColor != color { label.textColor = color }
    }
    var onDragEvent: ((NSEvent) -> Void)?
    var onDoubleClick: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var lastScreenPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = NSFont.systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        onDragEvent?(event)
    }

    override func mouseDragged(with event: NSEvent) { onDragEvent?(event) }
    override func mouseUp(with event: NSEvent) { onDragEvent?(event) }
}

/// Keep only color stops across a Settings relaunch. They can prime the first
/// paint, but must never count as a successful read of the new window.
@MainActor
final class SettingsSidebarTint {
    private struct Entry {
        let surface: TitlebarSurface
        let dark: Bool
        let time = ContinuousClock.now
    }
    private var entries: [Bool: Entry] = [:]

    func remember(_ surface: TitlebarSurface, active: Bool, dark: Bool) {
        entries[active] = Entry(surface: surface, dark: dark)
    }

    func recent(active: Bool, dark: Bool) -> TitlebarSurface? {
        guard let entry = entries[active], entry.dark == dark,
              entry.time.duration(to: .now) < .seconds(300) else { return nil }
        return entry.surface
    }
}

/// Owned by the window metadata. A reused overlay must never inherit a late
/// sample from a different window or the other side of a focus transition.
@MainActor
final class TitlebarSamples {
    private struct Request: Equatable {
        let window: CGRect
        let mask: CGRect
        let active: Bool
        let dark: Bool
        let notch: Bool
        let title: String
        let partiallyCovered: Bool
        let isSettingsSidebar: Bool
    }

    private var focused: TitlebarSurface?
    private var unfocused: TitlebarSurface?
    private var request: Request?
    private var pending: Task<Void, Never>?
    private(set) var isSamplingDrop = false
    typealias ReadSurface = @MainActor (CGWindowID, CGRect, CGRect, Set<CGWindowID>) async -> TitlebarSurface?
    private let readSurface: ReadSurface
    private var nextCheck: TimeInterval = 0
    private var confirmAfterPaint = false
    private var didCheckPaint = false
    private var missedReads = 0

    init(readSurface: @escaping ReadSurface = AccessibilityBridge.sampleTitlebarStyle) {
        self.readSurface = readSurface
    }

    func interruptCapture() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        isSamplingDrop = false
        nextCheck = 0
    }

    func update(
        view: TrafficLightMaskNSView, windowID: CGWindowID, window: CGRect,
        bar: NSWindow?, notch: Bool, mask: CGRect, active: Bool, title: String, moving: Bool,
        sidebar: SettingsSidebarTint? = nil,
        excluding previewWindows: Set<CGWindowID> = []
    ) {
        let appearance = bar?.effectiveAppearance ?? view.effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let current = Request(window: window, mask: mask, active: active, dark: dark, notch: notch,
                              title: title, partiallyCovered: !view.occludedLocalRects.isEmpty,
                              isSettingsSidebar: sidebar != nil)
        let now = ProcessInfo.processInfo.systemUptime
        if request != current || view.samples !== self {
            interruptCapture()
            let moved = request?.window.origin != window.origin
            // Crossing a notched display changes the shell caption, not
            // the native sidebar. Keep its tint until the new sample arrives.
            if request?.dark != dark || request?.isSettingsSidebar != current.isSettingsSidebar {
                focused = nil
                unfocused = nil
            }
            // The same window's other focus state is a better temporary
            // match than a nearly black caption on a translucent sidebar.
            let previous = (active ? focused ?? unfocused : unfocused ?? focused)
                ?? sidebar?.recent(active: active, dark: dark)
            view.samples = self
            let caption = ChromeBarAppearance(dark ? .dark : .light, notch: notch)
            let fallback = sidebar == nil ? NSColor(caption.fill(active: active)) : NSColor.windowBackgroundColor
            view.applyStyle(previous, fallback: fallback)
            request = current
            confirmAfterPaint = true
            missedReads = 0
            // Wait for the toolbar to settle when a good previous color exists.
            nextCheck = sidebar != nil || moved || previous == nil ? now : now + 0.2
        }
        let dropping = !previewWindows.isEmpty
        guard !moving || dropping, pending == nil, windowID != 0, dropping || now >= nextCheck else { return }
        // Avoid replacing an established color with a temporary highlight
        // around the native buttons. The first sample can still fix a visible
        // fallback while the pointer is resting over it.
        let hasMaterial = (active ? focused : unfocused) != nil
        if !dropping, hasMaterial, let pointer = CGEvent(source: nil)?.location, mask.contains(pointer) {
            nextCheck = now + 0.5
            return
        }
        isSamplingDrop = dropping
        pending = Task { @MainActor [weak self, weak view, readSurface] in
            guard !Task.isCancelled else { return }
            let surface = await readSurface(windowID, window, mask, previewWindows)
            // A gesture can end at its starting coordinates. Comparing the
            // request alone cannot distinguish its old and new captures.
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.isSamplingDrop = false
            guard request == current, let view, view.samples === self else { return }
            let finished = ProcessInfo.processInfo.systemUptime
            guard let surface else {
                missedReads += 1
                // A burst of AX notifications can otherwise use up every
                // retry before the first live frame has even composited.
                let retryDelay: TimeInterval = sidebar != nil && missedReads <= 3 ? 0.10 : 1.5
                if sidebar != nil && active && missedReads == 3 {
                    let allowed = AccessibilityBridge.hasScreenRecordingPermission()
                    ShellLogger.log("Settings sidebar window=\(windowID) awaiting color after 3 reads (screen access=\(allowed))")
                }
                nextCheck = dropping ? finished : finished + retryDelay
                return
            }
            if sidebar != nil && active && missedReads >= 3 {
                ShellLogger.log("Settings sidebar window=\(windowID) recovered after \(missedReads) missed reads")
            }
            missedReads = 0
            if active { focused = surface } else { unfocused = surface }
            if !current.partiallyCovered { sidebar?.remember(surface, active: active, dark: dark) }
            // Verify the actual composited result after a focus change or move.
            // A translucent sidebar can also change as windows move behind it.
            if !confirmAfterPaint && !didCheckPaint && !current.partiallyCovered {
                ShellLogger.log("Caption cover check window=\(windowID) center RGB deviation=\(surface.centerError)/255")
                didCheckPaint = true
            }
            if dropping || confirmAfterPaint {
                nextCheck = finished + (dropping ? 0.08 : 0.45)
                // A translucent sidebar can settle after the preview comes
                // down. Verify that first live read again before backing off.
                confirmAfterPaint = dropping
            } else if sidebar != nil {
                // Wallpaper and windows behind the glass can change even
                // when the frame and title stay fixed.
                nextCheck = finished + (active ? 2 : 10)
            } else {
                // An app can switch its own appearance without changing its
                // title, geometry or macOS theme. Recheck stable tints slowly.
                let stable = surface.isUniform && surface.centerError <= 2
                nextCheck = finished + (active ? (stable ? 20 : 6) : (stable ? 90 : 30))
            }
            view.applyStyle(surface)
            if sidebar != nil && !current.partiallyCovered && surface.centerError > 2 {
                view.needsDisplay = true
                view.displayIfNeeded()
            }
        }
    }
}

final class TrafficLightMaskNSView: NSView {
    weak var samples: TitlebarSamples?
    // Use the same top-left local coordinates as the AX geometry and mouse hit testing.
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    var occludedLocalRects: [CGRect] = [] {
        didSet { if oldValue != occludedLocalRects { needsDisplay = true } }
    }
    private var fill: CGImage?
    private var fallback: NSColor = .black
    private var lastSurface: TitlebarSurface?

    func applyStyle(_ surface: TitlebarSurface?, fallback color: NSColor? = nil) {
        let color = color ?? fallback
        guard lastSurface != surface || fallback != color else { return }
        lastSurface = surface
        fallback = color
        fill = surface?.makeImage(size: bounds.size)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        // The hover highlight can extend past the individual circles. Keep
        // the entire measured row opaque, including its four-point padding.
        context.saveGState()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).addClip()
        if let fill {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(fill, in: bounds)
        } else {
            context.setFillColor(fallback.cgColor)
            context.fill(bounds)
        }
        context.restoreGState()
        for rect in occludedLocalRects { context.clear(rect) }
    }
}
