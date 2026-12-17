import CoreGraphics
import Testing
@testable import Win11ShellCore

@Suite("Taskbar status items")
struct TaskbarLayoutTests {
    @Test("Recording controls stay inside the tray without covering apps")
    func recordingControls() {
        for width: CGFloat in [800, 1280, 1800, 3840] {
            let layout = TaskbarLayout(width: width, alignment: .center, appCount: 35, extraCount: 28,
                                       showsWidgets: true, showsPermissionWarning: true,
                                       showsSpotlightShortcut: true, showsSnip: true)
            let tray = 352 + 28 + TaskbarLayout.snipWidth + CGFloat(layout.visibleExtras) * TaskbarLayout.statusItemWidth
            #expect(layout.appOrigin + layout.appWidth + tray <= width)
        }
    }

    @Test("The wide desktop displays all extras to the right of centered apps")
    func wide() {
        let layout = TaskbarLayout(width: 3840, alignment: .center, appCount: 15, extraCount: 24,
                                   showsWidgets: true, showsPermissionWarning: false)
        #expect(layout.visibleExtras == 24)
        #expect(layout.appOrigin + layout.appWidth / 2 == 1920)
        #expect(!layout.scrollApps)
    }

    @Test("A crowded tray leaves room for the clock, settings, overflow and app icons")
    func crowded() {
        for width: CGFloat in [800, 1280, 1800, 3840] {
            for align in [TaskbarAlignment.left, .center] {
                let layout = TaskbarLayout(width: width, alignment: align, appCount: 45, extraCount: 50,
                                           showsWidgets: true, showsPermissionWarning: true)
                let right = CGFloat(layout.visibleExtras) * TaskbarLayout.statusItemWidth + 352
                #expect(layout.appOrigin + layout.appWidth + right <= width)
                #expect(layout.visibleExtras >= 4)
                #expect(layout.appOrigin >= (align == .left ? 0 : 108))
            }
        }
    }
}
