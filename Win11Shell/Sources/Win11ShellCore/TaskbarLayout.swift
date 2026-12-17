import CoreGraphics

/// Allocate each display independently. Leave the clock, quick settings and
/// overflow button accessible even if the row of running apps needs to scroll.
public struct TaskbarLayout {
    public static let statusItemWidth: CGFloat = 26
    public static let snipWidth: CGFloat = 112
    public let appWidth: CGFloat
    public let appOrigin: CGFloat
    public let scrollApps: Bool
    public let visibleExtras: Int

    public init(
        width: CGFloat, alignment: TaskbarAlignment, appCount: Int, extraCount: Int,
        showsWidgets: Bool, showsPermissionWarning: Bool, showsSpotlightShortcut: Bool = false,
        showsSnip: Bool = false
    ) {
        let fixedTray: CGFloat = (showsPermissionWarning ? 352 : 240) + (showsSpotlightShortcut ? 28 : 0)
            + (showsSnip ? Self.snipWidth : 0)
        let left: CGFloat = alignment == .center && showsWidgets ? 108 : 0
        let available = max(0, width - fixedTray - left)
        let apps = 56 + 44 * CGFloat(appCount)
        let reserved = min(CGFloat(min(4, extraCount)) * Self.statusItemWidth, max(0, available - 144))
        appWidth = min(apps, max(56, available - reserved))
        scrollApps = appWidth < apps
        let centered = (width - appWidth) / 2
        appOrigin = alignment == .left ? 0 : max(left, min(centered, width - appWidth - fixedTray - reserved))
        let right = max(0, width - fixedTray - appOrigin - appWidth)
        visibleExtras = min(extraCount, Int(right / Self.statusItemWidth))
    }
}
