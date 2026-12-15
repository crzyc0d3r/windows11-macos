import Testing
@testable import Win11ShellCore

@Suite("Quick Settings display brightness")
struct DisplayBrightnessTests {
    @Test("The built-in display reflects its own hardware value")
    func hardware() {
        let brightness = DisplayBrightness(canWrite: true, hardwareLevel: 0.787)
        #expect(!brightness.usesSoftwareDimming)
        #expect(brightness.level == 0.787)
    }

    @Test("Read-only, missing, and invalid monitor values select software dimming")
    func unsupported() {
        #expect(DisplayBrightness(canWrite: false, hardwareLevel: 0.8).usesSoftwareDimming)
        for value: Double? in [nil, 1000, -1, .nan] {
            let brightness = DisplayBrightness(canWrite: true, hardwareLevel: value)
            #expect(brightness.usesSoftwareDimming)
            #expect(brightness.level == 1)
        }
    }

    @Test("A dimmer survives refresh, never blacks out the display, and releases at 100%")
    func dimming() {
        func refreshed(_ level: Double) -> DisplayBrightness {
            DisplayBrightness(canWrite: true, hardwareLevel: 0.75, softwareLevel: level)
        }
        #expect(refreshed(0).level == 0.25)
        #expect(refreshed(0.5).usesSoftwareDimming)
        #expect(refreshed(0.5).level == 0.5)
        #expect(!refreshed(1).usesSoftwareDimming)
    }
}
