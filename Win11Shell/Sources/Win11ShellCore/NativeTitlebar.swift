import CoreGraphics

/// Measurements from a single Accessibility scan, in global top-left coordinates.
package enum NativeTitlebar {
    package enum Hit: Equatable, Sendable {
        case trafficLight
        case interactiveControl
        case nativeTitlebarDragSurface
        case ambiguousContainer
        case unknown
    }

    package enum Press: Equatable {
        case passThrough
        case block
        case clickOnly
    }

    /// Controls remain native. A bare title, native resize strip or traffic light
    /// must not initiate a second, independent Window Server gesture. A custom
    /// toolbar without accessible descendants can still receive a normal click.
    package static func press(
        at point: CGPoint, window: CGRect, covered: Bool, replacedHeight: CGFloat,
        lights: CGRect?, hit: () -> Hit
    ) -> Press {
        guard covered, window.contains(point) else { return .passThrough }
        let y = point.y - window.minY
        if y < WindowChromeGeometry.nativeTopOverlap { return .block }
        guard replacedHeight == 0 else { return .passThrough }
        let height = min(60, max(24, 2 * (lights?.midY ?? 17)))
        guard y < height else { return .passThrough }
        if let lights, lights.offsetBy(dx: window.minX, dy: window.minY).contains(point) { return .block }
        switch hit() {
        case .interactiveControl: return .passThrough
        case .trafficLight, .nativeTitlebarDragSurface: return .block
        case .unknown, .ambiguousContainer: return .clickOnly
        }
    }

    package typealias Child = (role: String, frame: CGRect, isTitle: Bool, isWindowButton: Bool)

    /// Only replace a plain title above a measured content boundary. A missing
    /// child or unreported frame could be a tab, search field or toolbar button.
    package static func replaceableHeight(
        window: CGRect?, mask: TrafficLightMask?, capabilities: WindowChromeCapabilities,
        childCount: Int, children: [Child]
    ) -> CGFloat {
        guard capabilities.showsAppMenus, let window, let mask, mask.buttonCount == 3,
              children.count == childCount, window.contains(mask.frameAX) else { return 0 }

        var title: CGRect?
        var contentTop = window.maxY
        var firstOtherTop = window.maxY
        var lights: [CGRect] = []
        for child in children {
            let frame = child.frame
            guard frame.size.width > 0, frame.size.height > 0,
                  window.contains(frame), child.role != "AXUnknown" else { return 0 }
            if child.isWindowButton {
                guard mask.frameAX.contains(frame) else { return 0 }
                if !lights.contains(frame) { lights.append(frame) }
            } else if child.isTitle {
                guard title == nil, child.role == "AXStaticText", frame.minX >= mask.frameAX.maxX else { return 0 }
                title = frame
            } else {
                firstOtherTop = min(firstOtherTop, frame.minY)
                switch child.role {
                case "AXToolbar", "AXTabGroup", "AXTab":
                    return 0
                case "AXGroup", "AXScrollArea", "AXSplitGroup", "AXTextArea", "AXWebArea":
                    if frame.width >= window.width - 2 && frame.height >= window.height / 2 {
                        contentTop = min(contentTop, frame.minY)
                    }
                default:
                    break
                }
            }
        }

        let height = (contentTop - window.minY).rounded(.down)
        let center = window.minY + height / 2
        // A margin above content alone is not evidence of a title bar. Both
        // the native title and the three buttons must be centered in that row.
        guard let title, lights.count == 3, (20...40).contains(height),
              firstOtherTop >= contentTop, title.maxY <= window.minY + height,
              mask.frameAX.maxY <= window.minY + height, abs(title.midY - center) <= 3,
              lights.allSatisfy({ abs($0.midY - center) <= 3 }) else { return 0 }
        return height
    }
}
