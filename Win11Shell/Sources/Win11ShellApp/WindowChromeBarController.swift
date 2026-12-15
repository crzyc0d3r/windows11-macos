import AppKit
import ApplicationServices
import Observation
import QuartzCore
import SwiftUI
import Win11ShellCore
import Win11ShellUI

private enum ChromeBarAppearance {
    static let fillColor = Color(red: 0.115, green: 0.115, blue: 0.132)
    static let inactiveFillColor = Color(red: 0.138, green: 0.138, blue: 0.155).opacity(0.95)
    static let notchFillColor = Color.black
    static let inactiveNotchFillColor = Color(red: 0.06, green: 0.06, blue: 0.07)
    static let outerBorderColor = Color.white.opacity(0.15)
    static let inactiveOuterBorderColor = Color.white.opacity(0.10)
    static let bottomDividerColor = Color.white.opacity(0.10)
    static let menuForeground = Color.white.opacity(0.90)
    static let titleForeground = Color.white.opacity(0.76)
    static let inactiveTitleForeground = Color.white.opacity(0.54)
    static let captionForeground = Color.white.opacity(0.86)
    static let inactiveCaptionForeground = Color.white.opacity(0.56)
    static let hoverFill = Color.white.opacity(0.12)
    static let closeHoverFill = Color(red: 0.77, green: 0.17, blue: 0.11)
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

    private func updateResizeCursor(forWindowPoint windowPoint: NSPoint) {
        let pt = convert(windowPoint, from: nil)
        if let edge = resizeEdge(atViewPoint: pt) {
            currentResizeEdge = edge
            Self.cursor(for: edge).set()
        } else {
            resetResizeCursor()
        }
    }

    private func resizeEdge(atViewPoint pt: NSPoint) -> WindowChromeGeometry.WindowResizeEdge? {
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
    var guardedMouseLocation: ((CGPoint, Bool) -> CGPoint?)?

    @MainActor
    private struct CachedWindowMeta {
        let samples = TitlebarSamples()
        let pid: pid_t
        let isStandard: Bool
        var isFullScreen: Bool
        var title: String
        var trafficLightRelOffset: CGRect?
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
    private var snapPanel: NonActivatingFloatingPanel?
    private var dragOutlinePanel: NonActivatingFloatingPanel?
    private var trafficLightMaskPanel: NonActivatingFloatingPanel?
    private var trafficLightMaskView: TrafficLightMaskNSView?
    private var backgroundMasks: [CGWindowID: BackgroundMaskEntry] = [:]
    private var backgroundBars: [CGWindowID: BackgroundBarEntry] = [:]
    private var cachedWindowMeta: [CGWindowID: CachedWindowMeta] = [:]
    private weak var dragZoneNSView: NSView?
    private weak var leftNotchDragZoneNSView: NSView?
    private var isFinishingDragDrop = false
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
    private var dragStartMouseAX: CGPoint = .zero
    private var dragStartWindowFrameAX: CGRect = .zero
    private var dragWasMaximized = false
    private var dragDidCrossThreshold = false
    private var dragGeneration: UInt64 = 0
    private var dragWindowSizeAX: CGSize = .zero
    private var dragGrabOffsetAX: CGPoint = .zero
    private nonisolated static let syntheticEventTag: Int64 = 0x57313153

    private struct NativeDragGuard {
        let pid: pid_t
        let windowID: CGWindowID
        let element: AXUIElement?
        let startOrigin: CGPoint
    }

    private var lastNormalization: (pid: pid_t, windowID: CGWindowID, frame: CGRect)?
    private var nativeDragGuard: NativeDragGuard?
    private var mouseDragTap: CFMachPort?
    private var mouseDragRunLoopSource: CFRunLoopSource?
    private var snapDismissWork: DispatchWorkItem?

    public init(model: RunningAppsModel, snapManager: WindowSnapManager) {
        self.model = model
        self.snapManager = snapManager
        super.init()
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
                if (self.isDraggingTargetWindow || self.activeWindowResize != nil)
                    && !self.isFinishingDragDrop && !physicalLeftDown {
                    self.cancelWindowDrag()
                }
                self.syncActiveWindow()
            }
        }
    }

    private func setInteractionActive(_ active: Bool) {
        guard isReportingInteraction != active else { return }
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
        bar.appearance = NSAppearance(named: .darkAqua)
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
            onDragDelta: { [weak self] dx, dy in
                self?.dragCurrentWindow(deltaX: dx, deltaY: dy)
            },
            onDragEnded: { [weak self] in
                self?.finishDraggingCurrentWindow()
            },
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
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid,
                      AccessibilityBridge.focusedWindow(for: win.pid)?.windowID == win.windowID else { return }
                self.closeWindow(win, bundleID: self.currentBundleID)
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
        skirt.appearance = NSAppearance(named: .darkAqua)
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
            Task { @MainActor [weak self] in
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
            let refreshControls = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                                   kAXSheetCreatedNotification, kAXWindowCreatedNotification].contains(notification as String)
            Task { @MainActor in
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

    public func syncActiveWindow() {
        if isDraggingTargetWindow || isFinishingDragDrop || activeWindowResize != nil {
            return
        }

        guard model.config.showWindowChromeBar,
              let front = NSWorkspace.shared.frontmostApplication,
              let bundleID = front.bundleIdentifier,
              bundleID != "com.apple.finder",
              model.config.usesExternalBar(for: bundleID),
              let win = AccessibilityBridge.focusedWindow(for: front.processIdentifier),
              !win.isMinimized,
              !win.isFullScreen,
              let screen = AccessibilityBridge.screenContaining(axFrame: win.axFrame)
        else {
            hideBar()
            return
        }

        let primaryH = AccessibilityBridge.primaryScreenHeight()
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
                visibleFrameCocoa: screen.visibleFrame,
                primaryScreenHeight: primaryH,
                barHeight: CGFloat(model.config.windowBarHeight),
                taskbarHeight: CGFloat(model.config.taskbarHeight),
                safeAreaTopInset: screen.safeAreaInsets.top
            ) {
                let attempted = lastNormalization?.pid == win.pid && lastNormalization?.windowID == win.windowID
                    && lastNormalization?.frame == win.axFrame
                if !attempted,
                   let normalized = WindowChromeGeometry.normalizedAXFrame(
                    forAXWindowFrame: win.axFrame,
                    screenFrameCocoa: screen.frame,
                    visibleFrameCocoa: screen.visibleFrame,
                    primaryScreenHeight: primaryH,
                    barHeight: CGFloat(model.config.windowBarHeight),
                    taskbarHeight: CGFloat(model.config.taskbarHeight),
                    safeAreaTopInset: screen.safeAreaInsets.top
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

        guard let layout = WindowChromeGeometry.dockedBarLayout(
            forAXWindowFrame: effectiveWin.axFrame,
            primaryScreenHeight: primaryH,
            screenFrameCocoa: effectiveScreen.frame,
            visibleFrameCocoa: effectiveScreen.visibleFrame,
            safeAreaTopInset: effectiveScreen.safeAreaInsets.top,
            auxiliaryTopLeftWidth: effectiveScreen.auxiliaryTopLeftArea?.width ?? 0,
            auxiliaryTopRightWidth: effectiveScreen.auxiliaryTopRightArea?.width ?? 0,
            barHeight: CGFloat(model.config.windowBarHeight),
            taskbarHeight: CGFloat(model.config.taskbarHeight)
        ) else {
            hideBar()
            return
        }
        let barRect = layout.frameCocoa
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

        let focusChanged = currentWindow?.windowID != effectiveWin.windowID || currentWindow?.pid != effectiveWin.pid
        let meta = windowMeta(
            for: effectiveWin,
            isFileExplorer: bundleID == model.config.fileExplorerBundleID,
            forceRefresh: focusChanged
        )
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

        // The app's menu can change between documents and dialogs in the same process.
        let now = ProcessInfo.processInfo.systemUptime
        if !meta.capabilities.showsAppMenus {
            if !state.menuItems.isEmpty { state.menuItems = [] }
        } else if contextChanged || now - lastMenuRefresh >= 1 {
            lastMenuRefresh = now
            state.menuItems = AccessibilityBridge.readAppMenuBar(pid: effectiveWin.pid).filter(\.isEnabled)
        }

        syncActivePanel(on: effectiveScreen)

        syncCornerSkirtPanel(
            barRect: barRect,
            effectiveSkirt: effectiveSkirt,
            leftClipped: leftClipped,
            rightClipped: rightClipped
        )

        let barAXRect = WindowChromeGeometry.cocoaRectToAX(barRect, primaryScreenHeight: primaryH)
        syncTrafficLightMask(
            for: effectiveWin,
            meta: meta,
            primaryScreenHeight: primaryH,
            barAXRect: barAXRect
        )
        syncBackgroundOverlays(
            frontWindowID: effectiveWin.windowID,
            frontBarAXRect: barAXRect,
            primaryScreenHeight: primaryH
        )
    }

    private var canResizeCurrentWindow: Bool {
        state.capabilities.allowsResize && !state.isNotchDocked && !state.isMaximized
    }

    private func syncActivePanel(on screen: NSScreen) {
        guard let panel else { return }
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

    private func hideBar() {
        currentWindow = nil
        snapDismissWork?.cancel()
        logicalBarFrameCocoa = .zero
        panel?.orderOut(nil)
        cornerSkirtPanel?.orderOut(nil)
        snapPanel?.orderOut(nil)
        dragOutlinePanel?.orderOut(nil)
        barHostingView?.resetResizeCursor()
        trafficLightMaskPanel?.orderOut(nil)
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

    @discardableResult
    private func applyOverlayFramesFast(
        forLiveBounds liveBounds: CGRect,
        windowID: CGWindowID,
        primaryScreenHeight: CGFloat,
        includeBackgroundMasks: Bool
    ) -> CGRect? {
        guard let screen = AccessibilityBridge.screenContaining(axFrame: liveBounds)
            ?? NSScreen.main
            ?? NSScreen.screens.first,
            let layout = WindowChromeGeometry.dockedBarLayout(
                forAXWindowFrame: liveBounds,
                primaryScreenHeight: primaryScreenHeight,
                screenFrameCocoa: screen.frame,
                visibleFrameCocoa: screen.visibleFrame,
                safeAreaTopInset: screen.safeAreaInsets.top,
                auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
                auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width ?? 0,
                barHeight: CGFloat(model.config.windowBarHeight),
                taskbarHeight: CGFloat(model.config.taskbarHeight)
            )
        else {
            return nil
        }

        let barRect = layout.frameCocoa
        let windowCocoa = WindowChromeGeometry.axRectToCocoa(liveBounds, primaryScreenHeight: primaryScreenHeight)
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

        syncActivePanel(on: screen)

        syncCornerSkirtPanel(
            barRect: barRect,
            effectiveSkirt: effectiveSkirt,
            leftClipped: leftClipped,
            rightClipped: rightClipped
        )

        let barAXRect = WindowChromeGeometry.cocoaRectToAX(barRect, primaryScreenHeight: primaryScreenHeight)
        if let rel = cachedWindowMeta[windowID]?.trafficLightRelOffset,
           let maskPanel = trafficLightMaskPanel {
            let axMask = CGRect(
                x: liveBounds.minX + rel.minX,
                y: liveBounds.minY + rel.minY,
                width: rel.width,
                height: rel.height
            )
            if barAXRect.contains(axMask) {
                maskPanel.orderOut(nil)
            } else {
                let cocoaMask = WindowChromeGeometry.axRectToCocoa(axMask, primaryScreenHeight: primaryScreenHeight)
                setPanelFrameFast(maskPanel, to: cocoaMask)
                if !maskPanel.isVisible {
                    maskPanel.displayIfNeeded()
                    maskPanel.orderFrontRegardless()
                }
            }
        }

        if includeBackgroundMasks {
            syncBackgroundOverlays(
                frontWindowID: windowID,
                frontBarAXRect: barAXRect,
                primaryScreenHeight: primaryScreenHeight
            )
        }
        return barAXRect
    }

    private func updateMaskVisibility(
        _ entry: BackgroundMaskEntry, frontRects: [CGRect], beforeDisplay: (() -> Void)? = nil
    ) {
        let occluders = entry.baseOccludingRectsAX + frontRects
        if WindowChromeGeometry.isFullyOccluded(entry.axRect, occludedBy: occluders) {
            if entry.panel.isVisible { entry.panel.orderOut(nil) }
            return
        }
        entry.view.occludedLocalRects = WindowChromeGeometry.occludedLocalRects(in: entry.axRect, occludedBy: occluders)
        beforeDisplay?()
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

    private func updateBackgroundMaskOcclusionInMemory(draggedWindowAXFrame: CGRect, draggedBarAXRect: CGRect) {
        let dynamicOccluders = foregroundOccluders(window: draggedWindowAXFrame, bar: draggedBarAXRect)
        for entry in backgroundMasks.values {
            updateMaskVisibility(entry, frontRects: dynamicOccluders)
        }
        for (wid, entry) in backgroundBars {
            let combinedOccluders = entry.baseOccludingRectsAX + dynamicOccluders
            if WindowChromeGeometry.isFullyOccluded(entry.axPanelRect, occludedBy: combinedOccluders) {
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
            _ = wid
        }
    }

    private func syncOverlayPositionsFromWindowServer() {
        guard !isDraggingTargetWindow,
              activeWindowResize == nil,
              let win = currentWindow,
              let liveBounds = AccessibilityBridge.liveWindowBounds(windowID: win.windowID)
        else {
            return
        }

        let primaryH = AccessibilityBridge.primaryScreenHeight()
        if let barAXRect = applyOverlayFramesFast(
            forLiveBounds: liveBounds,
            windowID: win.windowID,
            primaryScreenHeight: primaryH,
            includeBackgroundMasks: false
        ) {
            updateBackgroundMaskOcclusionInMemory(
                draggedWindowAXFrame: liveBounds,
                draggedBarAXRect: barAXRect
            )
        }
    }

    private func syncBackgroundOverlays(
        frontWindowID: CGWindowID?,
        frontBarAXRect: CGRect?,
        primaryScreenHeight: CGFloat
    ) {
        guard model.config.showWindowChromeBar,
              AccessibilityBridge.hasAccessibilityPermission(prompt: false)
        else {
            hideAllBackgroundOverlays()
            return
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let snapshots = AccessibilityBridge.onScreenNormalWindows()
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
                continue
            }
            if let frontWindowID, snap.windowID == frontWindowID { continue }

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
            let meta = resolveBackgroundWindowMeta(
                for: snap,
                allSnapshots: snapshots,
                isFileExplorer: isFileExplorer,
                resolvedPIDsThisPass: &resolvedPIDsThisPass
            )

            guard let meta, meta.isStandard, !meta.isFullScreen else {
                backgroundMasks[snap.windowID]?.panel.orderOut(nil)
                backgroundMasks.removeValue(forKey: snap.windowID)
                backgroundBars[snap.windowID]?.panel.orderOut(nil)
                backgroundBars.removeValue(forKey: snap.windowID)
                occludingRectsAX.append(snap.axBounds)
                continue
            }

            // The foreground rects occlude the bezel only when the foreground window occupies it.
            if let screen = AccessibilityBridge.screenContaining(axFrame: snap.axBounds),
               let layout = WindowChromeGeometry.dockedBarLayout(
                forAXWindowFrame: snap.axBounds,
                primaryScreenHeight: primaryScreenHeight,
                screenFrameCocoa: screen.frame,
                visibleFrameCocoa: screen.visibleFrame,
                safeAreaTopInset: screen.safeAreaInsets.top,
                auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
                auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width ?? 0,
                barHeight: CGFloat(model.config.windowBarHeight),
                taskbarHeight: CGFloat(model.config.taskbarHeight)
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
                        p.appearance = NSAppearance(named: .darkAqua)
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
                    if WindowChromeGeometry.isFullyOccluded(bgPanelAXRect, occludedBy: baseOccluders + frontRects) {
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
                    updateMaskVisibility(entry, frontRects: frontRects) {
                        meta.samples.update(
                            view: entry.view, windowID: snap.windowID, window: snap.axBounds,
                            mask: rect, active: false, title: meta.title, moving: self.isExternalMouseDragging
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
            meta.windowSize = win.axFrame.size
            meta.checkedAt = now
            let chrome = AccessibilityBridge.windowChrome(for: win.element, isFileExplorer: isFileExplorer)
            if let chrome { meta.capabilities = chrome.capabilities }
            if isFileExplorer && !meta.capabilities.isDialog {
                meta.trafficLightRelOffset = nil
            } else if let rect = chrome?.mask?.relativeRect {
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
            meta.samples.update(
                view: view, windowID: win.windowID, window: win.axFrame,
                mask: axMaskRect, active: true, title: meta.title, moving: isExternalMouseDragging
            )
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
        guard state.capabilities.allowsMinimize else { return }
        if let win = currentWindow {
            AccessibilityBridge.setMinimized(win.element, minimized: true)
            hideBar()
        } else {
            snapManager.minimizeFrontWindow()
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
              let win = AccessibilityBridge.focusedWindow(for: front.processIdentifier) else { return }
        closeWindow(win, bundleID: bundleID)
    }

    private func closeWindow(_ win: AXWindowInfo, bundleID: String) {
        let isExplorer = bundleID == model.config.fileExplorerBundleID
        guard let app = NSRunningApplication(processIdentifier: win.pid),
              app.bundleIdentifier == bundleID,
              let chrome = AccessibilityBridge.windowChrome(for: win.element, isFileExplorer: isExplorer),
              chrome.capabilities.allowsClose else { return }
        if let close = chrome.closeButton {
            guard AccessibilityBridge.performPress(close) else { return }
        } else {
            // Explorer hides its native buttons. Only send its Close command
            // after the intended window has focus, including background clicks.
            guard isExplorer, !chrome.capabilities.isDialog else { return }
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

        guard !chrome.capabilities.isDialog else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self else { return }
            self.syncActiveWindow()
            // A save sheet, a cancelled close or an AX timeout must leave the app alone.
            guard !app.isTerminated, AccessibilityBridge.hasNoWindows(pid: win.pid) else { return }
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
        fastDragSyncTimer?.invalidate()
        fastDragSyncTimer = nil
        if let tap = mouseDragTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = mouseDragRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        mouseDragTap = nil
        mouseDragRunLoopSource = nil
        isExternalMouseDragging = false
        isBlockingNativeTitlebarDrag = false
        nativeDragGuard = nil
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

        // Auto-hide still reveals the Mac menu on edge hover. Keep the physical
        // pointer and the delivered event together, including during a snap drag.
        let point = event.location
        if (type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged || type == .otherMouseDragged),
           let guarded = MainActor.assumeIsolated({
               let titleDrag = type == .leftMouseDragged && activeWindowResize == nil &&
                   (isDraggingTargetWindow || explorerCaptionPress)
               return guardedMouseLocation?(point, titleDrag)
           }) {
            CGWarpMouseCursorPosition(guarded)
            event.location = guarded
        }
        let locationAX = event.location
        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        let swallow = MainActor.assumeIsolated { () -> Bool in
            switch type {
            case .leftMouseDown:
                explorerCaptionPress = false
                return handleTapMouseDown(locationAX: locationAX, clickCount: clickCount)
            case .leftMouseDragged:
                return handleTapMouseDragged(locationAX: locationAX)
            case .leftMouseUp:
                explorerCaptionPress = false
                return handleTapMouseUp(locationAX: locationAX)
            default:
                return false
            }
        }

        return swallow ? nil : Unmanaged.passUnretained(event)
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

    // The real window stays on screen and keeps focus. Only this click-through
    // outline moves until the user releases the mouse.
    private func showDragOutline(for frameAX: CGRect) {
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let window = WindowChromeGeometry.axRectToCocoa(frameAX, primaryScreenHeight: primaryH)
        let height = CGFloat(model.config.windowBarHeight)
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
            AccessibilityBridge.setMinimized(win.element, minimized: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.syncActiveWindow()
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

    private func closeBackgroundWindow(pid: pid_t, windowID: CGWindowID, bundleID: String) {
        guard let win = AccessibilityBridge.standardWindows(for: pid).first(where: { $0.windowID == windowID }) else { return }
        closeWindow(win, bundleID: bundleID)
    }

    private func beginResize(
        of win: AXWindowInfo, frame: CGRect, screen: NSScreen?, bundleID: String,
        edge: WindowChromeGeometry.WindowResizeEdge, mouseAX: CGPoint, capabilities: WindowChromeCapabilities
    ) {
        let primaryHeight = AccessibilityBridge.primaryScreenHeight()
        let top = screen.map { primaryHeight - min($0.visibleFrame.maxY, $0.frame.maxY - $0.safeAreaInsets.top) } ?? 0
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
            minWindowTopAX: min(frame.minY, top + CGFloat(model.config.windowBarHeight)),
            maxWindowBottomAX: model.config.taskbarAutoHide ? nil : bottom
        )
        ChromeBarHostingView<WindowChromeBarView>.cursor(for: edge).set()
        snapManager.suppressGlobalDragMonitor = true
        snapDismissWork?.cancel()
        snapPanel?.orderOut(nil)
        setInteractionActive(true)
    }

    private func handleTapMouseDown(locationAX: CGPoint, clickCount: Int64) -> Bool {
        guard !isFinishingDragDrop else { return false }
        isBlockingNativeTitlebarDrag = false
        nativeDragGuard = nil

        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let cocoaPt = NSPoint(x: locationAX.x, y: primaryH - locationAX.y)
        let hittingSnapPanel = snapPanel?.isVisible == true && snapPanel?.frame.contains(cocoaPt) == true

        // 0. 8-edge window resize across [bar ∪ window] BEFORE bar drag, NativeDragGuard, and external drag sync.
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
                        visibleFrameCocoa: $0.visibleFrame,
                        safeAreaTopInset: $0.safeAreaInsets.top,
                        auxiliaryTopLeftWidth: $0.auxiliaryTopLeftArea?.width ?? 0,
                        auxiliaryTopRightWidth: $0.auxiliaryTopRightArea?.width ?? 0,
                        barHeight: barH,
                        taskbarHeight: CGFloat(model.config.taskbarHeight)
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
        if let panel, panel.isVisible, activeBarHitRect.contains(cocoaPt) {
            if let win = currentWindow,
               isPointInDragZone(cocoaPt) {
                if clickCount == 2 {
                    DispatchQueue.main.async { [weak self] in
                        self?.toggleMaximizeCurrentWindow()
                    }
                    return true
                }

                let fastFrame = AccessibilityBridge.liveWindowBounds(windowID: win.windowID) ?? win.axFrame
                let screen = AccessibilityBridge.screenContaining(axFrame: fastFrame) ?? NSScreen.main ?? NSScreen.screens.first
                dragTargetWindow = AXWindowInfo(
                    pid: win.pid,
                    windowID: win.windowID,
                    title: win.title,
                    axFrame: fastFrame,
                    isMinimized: win.isMinimized,
                    isFullScreen: win.isFullScreen,
                    element: win.element
                )
                dragStartMouseAX = locationAX
                dragStartWindowFrameAX = fastFrame
                dragWasMaximized = state.capabilities.allowsMaximize && (screen.map { snapManager.shouldRestoreSizeOnDrag(dragTargetWindow!, on: $0) } ?? false)
                dragDidCrossThreshold = false
                dragGeneration &+= 1
                dragWindowSizeAX = fastFrame.size
                dragGrabOffsetAX = CGPoint(
                    x: locationAX.x - fastFrame.minX,
                    y: locationAX.y - fastFrame.minY
                )
                isDraggingTargetWindow = true
                barHostingView?.resetResizeCursor()
                setInteractionActive(true)
                snapManager.suppressGlobalDragMonitor = true
                snapPanel?.orderOut(nil)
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
                case .close: self?.closeBackgroundWindow(pid: pid, windowID: wid, bundleID: bid)
                case .maximize: self?.toggleMaximizeBackgroundWindow(pid: pid, windowID: wid, bundleID: bid)
                case .minimize: self?.minimizeBackgroundWindow(pid: pid, windowID: wid)
                case nil: self?.focusBackgroundWindow(pid: pid, windowID: wid)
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

        // 5. Arm NativeDragGuard in native OS titlebar band WITHOUT swallowing leftMouseDown (preserves all tabs/buttons/controls).
        if !hittingShellWindow
            && model.config.showWindowChromeBar
            && AccessibilityBridge.hasAccessibilityPermission(prompt: false) {
            let selfPID = ProcessInfo.processInfo.processIdentifier
            if let snap = AccessibilityBridge.onScreenNormalWindows().first(where: {
                $0.pid != selfPID && $0.axBounds.contains(locationAX)
            }) {
                let bundleID = NSRunningApplication(processIdentifier: snap.pid)?.bundleIdentifier ?? ""
                let excluded = bundleID == "com.apple.finder"
                    || !model.config.usesExternalBar(for: bundleID)
                let isFullscreen: Bool
                if let screen = AccessibilityBridge.screenContaining(axFrame: snap.axBounds) {
                    isFullscreen = WindowChromeGeometry.isFullscreenWindow(
                        WindowChromeGeometry.axRectToCocoa(snap.axBounds, primaryScreenHeight: primaryH),
                        on: screen.frame
                    )
                } else {
                    isFullscreen = false
                }

                // Only the integrated tab strip needs the deeper snap inset.
                // Leave file drags and native top-corner resizes alone.
                if bundleID == model.config.fileExplorerBundleID && !isFullscreen {
                    explorerCaptionPress = WindowChromeGeometry.isInNativeTitlebarBand(
                        axPoint: locationAX, windowAXFrame: snap.axBounds, titlebarHeight: 40, resizeBorder: 5
                    )
                }
                if !excluded && !isFullscreen {
                    let trafficLightRel = cachedWindowMeta[snap.windowID]?.trafficLightRelOffset
                    if let trafficLightRel {
                        let estimatedH = WindowChromeGeometry.estimatedNativeTitlebarHeight(
                            trafficLightRelativeRect: trafficLightRel
                        )
                        let titlebarH = snap.axBounds.height >= 160
                            ? min(max(52, estimatedH), snap.axBounds.height * 0.35)
                            : estimatedH
                        if WindowChromeGeometry.isInNativeTitlebarBand(
                            axPoint: locationAX,
                            windowAXFrame: snap.axBounds,
                            titlebarHeight: titlebarH,
                            resizeBorder: 4
                        ) {
                            let targetElement = (snap.windowID == currentWindow?.windowID) ? currentWindow?.element : nil
                            nativeDragGuard = NativeDragGuard(
                                pid: snap.pid,
                                windowID: snap.windowID,
                                element: targetElement,
                                startOrigin: snap.axBounds.origin
                            )
                            return false
                        }
                    }
                }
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
                isExternalMouseDragging = true
                startFastDragSyncTimer()
            }
        }
        return false
    }

    private func handleTapMouseDragged(locationAX: CGPoint) -> Bool {
        if isBlockingNativeTitlebarDrag {
            return true
        }
        if let guardInfo = nativeDragGuard {
            if let live = AccessibilityBridge.liveWindowBounds(windowID: guardInfo.windowID),
               hypot(live.origin.x - guardInfo.startOrigin.x, live.origin.y - guardInfo.startOrigin.y) >= 1.0 {
                isBlockingNativeTitlebarDrag = true
                nativeDragGuard = nil

                let axEl = guardInfo.element ?? AccessibilityBridge.standardWindows(for: guardInfo.pid).first(where: { $0.windowID == guardInfo.windowID })?.element
                if let axEl {
                    AccessibilityBridge.setPosition(axEl, origin: guardInfo.startOrigin)
                }

                if let cancelUp = CGEvent(
                    mouseEventSource: nil,
                    mouseType: .leftMouseUp,
                    mouseCursorPosition: locationAX,
                    mouseButton: .left
                ) {
                    cancelUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    cancelUp.post(tap: .cgSessionEventTap)
                }

                let startOrigin = guardInfo.startOrigin
                let targetWID = guardInfo.windowID
                let targetPID = guardInfo.pid
                for delay in [0.015, 0.050] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        if let currentBounds = AccessibilityBridge.liveWindowBounds(windowID: targetWID),
                           hypot(currentBounds.origin.x - startOrigin.x, currentBounds.origin.y - startOrigin.y) >= 1.0 {
                            let el = axEl ?? AccessibilityBridge.standardWindows(for: targetPID).first(where: { $0.windowID == targetWID })?.element
                            if let el {
                                AccessibilityBridge.setPosition(el, origin: startOrigin)
                            }
                        }
                        self?.syncActiveWindow()
                    }
                }
                return true
            }
            return false
        }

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
                dragGrabOffsetAX = CGPoint(x: dragWindowSizeAX.width / 2, y: -CGFloat(model.config.windowBarHeight) / 2)
            }
        }
        if state.capabilities.allowsMaximize {
            snapManager.updateDragPreview(mouseLocationCocoa: mouseCocoa(at: locationAX))
        }
        if snapManager.currentPreviewZone != nil {
            dragOutlinePanel?.orderOut(nil)
        } else {
            showDragOutline(for: moveTarget(at: locationAX))
        }
        return true
    }

    private func mouseCocoa(at locationAX: CGPoint) -> NSPoint {
        NSPoint(x: locationAX.x, y: AccessibilityBridge.primaryScreenHeight() - locationAX.y)
    }

    private func moveTarget(at locationAX: CGPoint) -> CGRect {
        let point = mouseCocoa(at: locationAX)
        let screen = NSScreen.screens.first { $0.frame.contains(point) }
            ?? AccessibilityBridge.screenContaining(axFrame: dragStartWindowFrameAX)
        let screenTop = screen.map {
            AccessibilityBridge.primaryScreenHeight() - min($0.visibleFrame.maxY, $0.frame.maxY - $0.safeAreaInsets.top)
        } ?? 0
        return CGRect(
            x: (locationAX.x - dragGrabOffsetAX.x).rounded(),
            y: max(screenTop + CGFloat(model.config.windowBarHeight), (locationAX.y - dragGrabOffsetAX.y).rounded()),
            width: dragWindowSizeAX.width, height: dragWindowSizeAX.height
        )
    }

    private func cancelWindowDrag() {
        dragGeneration &+= 1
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
        nativeDragGuard = nil
        if isBlockingNativeTitlebarDrag {
            isBlockingNativeTitlebarDrag = false
            return true
        }
        if isExternalMouseDragging {
            isExternalMouseDragging = false
            fastDragSyncTimer?.invalidate()
            fastDragSyncTimer = nil
            DispatchQueue.main.async { [weak self] in self?.syncActiveWindow() }
        }

        let resize = activeWindowResize
        guard let win = resize?.window ?? dragTargetWindow else { return false }
        guard resize?.didCrossThreshold ?? dragDidCrossThreshold else {
            cancelWindowDrag()
            return true
        }

        let target = resize?.frame(at: locationAX) ?? moveTarget(at: locationAX)
        let bundleID = resize?.bundleID ?? currentBundleID
        let canSnap = resize == nil && state.capabilities.allowsMaximize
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

        // Never block the event tap on a cross-process AX call. Commit once,
        // then align the bar to the bounds the application actually accepted.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.dragGeneration == generation else { return }
            defer {
                self.cancelWindowDrag()
                self.syncActiveWindow()
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == win.pid else { return }
            let snapped = canSnap && self.snapManager.commitDragSnapIfActive(window: win, bundleID: bundleID)
            if !snapped {
                if clearRestore { self.snapManager.clearSavedRestoreFrame(for: win, bundleID: bundleID) }
                AccessibilityBridge.applyWindowChange(win, to: target, resizeEdge: resize?.edge)
            }
            if self.currentWindow?.windowID == win.windowID {
                self.syncOverlayPositionsFromWindowServer()
            }
        }
        return true
    }

    private func startFastDragSyncTimer() {
        fastDragSyncTimer?.invalidate()
        fastDragSyncTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isExternalMouseDragging else { return }
                self.syncOverlayPositionsFromWindowServer()
            }
        }
    }

    private func dragCurrentWindow(deltaX: CGFloat, deltaY: CGFloat) {
        guard let win = currentWindow, panel != nil else { return }
        if !isDraggingTargetWindow {
            setInteractionActive(true)
        }
        isDraggingTargetWindow = true
        snapManager.suppressGlobalDragMonitor = true
        let primaryH = AccessibilityBridge.primaryScreenHeight()
        let barH = CGFloat(model.config.windowBarHeight)
        let screen = AccessibilityBridge.screenContaining(axFrame: win.axFrame)
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let screenTopAX = screen.map { primaryH - min($0.visibleFrame.maxY, $0.frame.maxY - $0.safeAreaInsets.top) } ?? 0
        let minTopAX = screenTopAX + barH
        let newOrigin = CGPoint(
            x: win.axFrame.origin.x + deltaX,
            y: max(minTopAX, win.axFrame.origin.y - deltaY)
        )
        AccessibilityBridge.setPosition(win.element, origin: newOrigin)
        let actualFrame = AccessibilityBridge.liveWindowBounds(windowID: win.windowID)
            ?? CGRect(origin: newOrigin, size: win.axFrame.size)
        let updated = AXWindowInfo(
            pid: win.pid,
            windowID: win.windowID,
            title: win.title,
            axFrame: actualFrame,
            isMinimized: win.isMinimized,
            isFullScreen: win.isFullScreen,
            element: win.element
        )
        currentWindow = updated
        _ = applyOverlayFramesFast(
            forLiveBounds: actualFrame,
            windowID: win.windowID,
            primaryScreenHeight: primaryH,
            includeBackgroundMasks: false
        )
        if state.capabilities.allowsMaximize { snapManager.updateDragPreview(mouseLocationCocoa: NSEvent.mouseLocation) }
    }

    private func finishDraggingCurrentWindow() {
        let win = currentWindow
        let bid = currentBundleID.isEmpty ? nil : currentBundleID
        isDraggingTargetWindow = false
        setInteractionActive(false)
        snapManager.suppressGlobalDragMonitor = false
        if state.capabilities.allowsMaximize { _ = snapManager.commitDragSnapIfActive(window: win, bundleID: bid) }
        syncActiveWindow()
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
    let state: WindowChromeBarState
    let onMenuClick: (MirroredMenuItem, NSView) -> Void
    let onOverflowMenusClick: ([MirroredMenuItem], NSView) -> Void
    let onDragZoneReady: (NSView) -> Void
    let onLeftDragZoneReady: (NSView) -> Void
    let onDragDelta: (CGFloat, CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDoubleClickTitle: () -> Void
    let onMinimize: () -> Void
    let onMaximize: () -> Void
    let onClose: () -> Void
    let onHoverMaximize: (Bool, NSRect) -> Void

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
                            onViewReady: onLeftDragZoneReady,
                            onDragDelta: onDragDelta,
                            onDragEnded: onDragEnded,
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
                            onViewReady: onDragZoneReady,
                            onDragDelta: onDragDelta,
                            onDragEnded: onDragEnded,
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
                        onViewReady: onDragZoneReady,
                        onDragDelta: onDragDelta,
                        onDragEnded: onDragEnded,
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
        .background {
            if state.isNotchDocked {
                ChromeBarAppearance.notchFillColor
                    .overlay(
                        Rectangle()
                            .frame(height: 0.5)
                            .foregroundStyle(Color.white.opacity(0.14)),
                        alignment: .bottom
                    )
            } else {
                ChromeBarAppearance.fillColor
            }
        }
        .overlay(alignment: .bottom) {
            if !state.isNotchDocked {
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundStyle(ChromeBarAppearance.bottomDividerColor)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if !state.isNotchDocked {
                barShape
                    .strokeBorder(ChromeBarAppearance.outerBorderColor, lineWidth: 0.75)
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
                    .frame(width: 15, height: 15)
                    .padding(.leading, 8)
            }

            let visibleMenus = Array(state.menuItems.prefix(visibleCount))
            let overflowMenus = Array(state.menuItems.dropFirst(visibleCount))

            ForEach(Array(visibleMenus.enumerated()), id: \.offset) { _, item in
                MenuAnchorButton(title: item.title) { anchorView in
                    onMenuClick(item, anchorView)
                }
            }

            if !overflowMenus.isEmpty {
                MenuAnchorButton(title: "•••") { anchorView in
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
    func symbol(maximized: Bool) -> String {
        switch self {
        case .minimize: "minus"
        case .maximize: maximized ? "square.on.square" : "square"
        case .close: "xmark"
        }
    }

    func label(maximized: Bool) -> String {
        switch self {
        case .minimize: "Minimize"
        case .maximize: maximized ? "Restore" : "Maximize"
        case .close: "Close"
        }
    }
}

private struct CaptionGlyphs: View {
    let capabilities: WindowChromeCapabilities
    let height: CGFloat
    var isMaximized = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(capabilities.buttons, id: \.self) { button in
                Image(systemName: button.symbol(maximized: isMaximized))
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(width: WindowChromeCapabilities.buttonWidth, height: height)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct CornerSkirtOverlayView: View {
    let state: CornerSkirtState

    var body: some View {
        let roundLeft = !state.isLeftEdgeClipped
        let roundRight = !state.isRightEdgeClipped
        let shape = CornerSkirtCutoutShape(
            innerCornerRadius: ChromeBarAppearance.windowInnerCornerRadius,
            topRimOverlap: ChromeBarAppearance.topRimOverlap,
            edgeRimInset: ChromeBarAppearance.edgeRimInset,
            roundTopLeft: roundLeft,
            roundTopRight: roundRight
        )
        ChromeBarAppearance.fillColor
            .overlay(alignment: .leading) {
                if roundLeft {
                    Rectangle()
                        .fill(ChromeBarAppearance.outerBorderColor)
                        .frame(width: 0.75)
                }
            }
            .overlay(alignment: .trailing) {
                if roundRight {
                    Rectangle()
                        .fill(ChromeBarAppearance.outerBorderColor)
                        .frame(width: 0.75)
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
    }
}

private struct BackgroundChromeBarView: View {
    let state: BackgroundChromeBarState

    var body: some View {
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
                            .frame(width: 14, height: 14)
                            .padding(.leading, 8)
                    }

                    if state.isNotchDocked {
                        Spacer(minLength: 0)
                            .frame(width: max(0, state.leftNotchWidth + state.notchWidth - 28))
                    }
                    Spacer(minLength: 8)

                    Text(state.windowTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ChromeBarAppearance.inactiveTitleForeground)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                CaptionGlyphs(capabilities: state.capabilities, height: barHeight, isMaximized: state.isMaximized)
                    .foregroundStyle(ChromeBarAppearance.inactiveCaptionForeground)
            }
            .frame(height: barHeight)

            if skirtHeight > 0.5 {
                Color.clear
                    .frame(height: skirtHeight)
            }
        }
        .frame(height: barHeight + skirtHeight, alignment: .top)
        .background {
            if state.isNotchDocked {
                ChromeBarAppearance.inactiveNotchFillColor
            } else {
                ChromeBarAppearance.inactiveFillColor
            }
        }
        .overlay(alignment: .top) {
            if !state.isNotchDocked {
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundStyle(ChromeBarAppearance.bottomDividerColor)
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
                .strokeBorder(ChromeBarAppearance.inactiveOuterBorderColor, lineWidth: 0.75)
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
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(ChromeBarAppearance.menuForeground)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hovered ? ChromeBarAppearance.hoverFill : .clear)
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
            Image(systemName: button.symbol(maximized: isMaximized))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(hovered ? .white : ChromeBarAppearance.captionForeground)
                .frame(width: WindowChromeCapabilities.buttonWidth, height: height)
                .background(hovered ? (button == .close ? ChromeBarAppearance.closeHoverFill : ChromeBarAppearance.hoverFill) : .clear)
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
    let onViewReady: (NSView) -> Void
    let onDragDelta: (CGFloat, CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> TitleDragNSView {
        let v = TitleDragNSView()
        v.onDragDelta = onDragDelta
        v.onDragEnded = onDragEnded
        v.onDoubleClick = onDoubleClick
        v.title = title
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateNSView(_ nsView: TitleDragNSView, context: Context) {
        nsView.title = title
        nsView.onDragDelta = onDragDelta
        nsView.onDragEnded = onDragEnded
        nsView.onDoubleClick = onDoubleClick
        onViewReady(nsView)
    }
}

private final class TitleDragNSView: NSView {
    var title: String = "" {
        didSet { label.stringValue = title }
    }
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var lastScreenPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.76)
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
        var lastPoint = NSEvent.mouseLocation
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            switch next.type {
            case .leftMouseDragged:
                let current = NSEvent.mouseLocation
                let dx = current.x - lastPoint.x
                let dy = current.y - lastPoint.y
                lastPoint = current
                if abs(dx) > 0.1 || abs(dy) > 0.1 {
                    onDragDelta?(dx, dy)
                }
            case .leftMouseUp:
                onDragEnded?()
                return
            default:
                break
            }
        }
        onDragEnded?()
    }
}

/// Owned by the window metadata. A reused overlay must never inherit a late
/// sample from a different window or the other side of a focus transition.
@MainActor
private final class TitlebarSamples {
    private struct Request: Equatable {
        let window: CGRect
        let mask: CGRect
        let active: Bool
        let dark: Bool
        let title: String
        let partiallyCovered: Bool
    }

    private var focused: TitlebarSurface?
    private var unfocused: TitlebarSurface?
    private var request: Request?
    private var pending = false
    private var nextCheck: TimeInterval = 0
    private var confirmAfterPaint = false
    private var didCheckPaint = false

    func update(
        view: TrafficLightMaskNSView, windowID: CGWindowID, window: CGRect,
        mask: CGRect, active: Bool, title: String, moving: Bool
    ) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let current = Request(window: window, mask: mask, active: active, dark: dark,
                              title: title, partiallyCovered: !view.occludedLocalRects.isEmpty)
        let previous = active ? focused : unfocused
        let now = ProcessInfo.processInfo.systemUptime
        if request != current || view.samples !== self {
            view.samples = self
            view.applyStyle(previous ?? focused ?? unfocused, dark: dark)
            request = current
            confirmAfterPaint = true
            // Wait for the toolbar to settle when a good previous color exists.
            nextCheck = previous == nil ? now : now + 0.2
        }
        guard !moving, !pending, windowID != 0, now >= nextCheck,
              AccessibilityBridge.hasScreenRecordingPermission() else { return }
        pending = true
        Task { @MainActor [weak self, weak view] in
            let surface = await AccessibilityBridge.sampleTitlebarStyle(
                windowID: windowID, windowAXFrame: window, mask: mask
            )
            guard let self else { return }
            self.pending = false
            guard request == current, let view, view.samples === self else { return }
            let finished = ProcessInfo.processInfo.systemUptime
            guard let surface else {
                nextCheck = finished + 1.5
                return
            }
            if active { focused = surface } else { unfocused = surface }
            // Verify the actual composited result after a focus change or move.
            // A translucent sidebar can also change as windows move behind it.
            if !confirmAfterPaint && !didCheckPaint && !current.partiallyCovered {
                ShellLogger.log("Caption cover check window=\(windowID) center RGB deviation=\(surface.centerError)/255")
                didCheckPaint = true
            }
            if confirmAfterPaint {
                nextCheck = finished + 0.45
                confirmAfterPaint = false
            } else {
                nextCheck = surface.isUniform && surface.centerError <= 2 ? .infinity : finished + (active ? 5 : 15)
            }
            view.applyStyle(surface, dark: dark)
        }
    }
}

private final class TrafficLightMaskNSView: NSView {
    weak var samples: TitlebarSamples?
    // Use the same top-left local coordinates as the AX geometry and mouse hit testing.
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    var occludedLocalRects: [CGRect] = [] {
        didSet { if oldValue != occludedLocalRects { needsDisplay = true } }
    }
    private var fill: CGImage?
    private var fallback: NSColor = .windowBackgroundColor
    private var lastSurface: TitlebarSurface?

    func applyStyle(_ surface: TitlebarSurface?, dark: Bool) {
        let color = NSColor(white: dark ? 0.12 : 0.925, alpha: 1)
        guard lastSurface != surface || fallback != color else { return }
        lastSurface = surface
        fallback = color
        fill = surface?.makeImage(size: bounds.size)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        // Blend the outside two points into the live material. The original
        // four-point padding leaves an opaque rim around every native button.
        for (inset, alpha): (CGFloat, CGFloat) in [(0, 0.22), (1, 0.55), (2, 1)] {
            context.saveGState()
            NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 3, yRadius: 3).addClip()
            context.setAlpha(alpha)
            if let fill {
                context.translateBy(x: 0, y: bounds.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(fill, in: bounds)
            } else {
                context.setFillColor(fallback.cgColor)
                context.fill(bounds)
            }
            context.restoreGState()
        }
        for rect in occludedLocalRects { context.clear(rect) }
    }
}
