/// Hardware levels are normalized. A read-only monitor can still report a
/// value, including sentinels such as 1000, so require both capabilities.
public struct DisplayBrightness: Equatable, Sendable {
    public let usesSoftwareDimming: Bool
    public let level: Double

    public var range: ClosedRange<Double> {
        usesSoftwareDimming ? 0.25...1 : 0.05...1
    }

    public init(canWrite: Bool, hardwareLevel: Double?, softwareLevel: Double = 1) {
        if canWrite, let hardwareLevel, (0...1).contains(hardwareLevel), softwareLevel == 1 {
            usesSoftwareDimming = false
            level = max(0.05, hardwareLevel)
        } else {
            // Always allow enough light to reach the slider again. Returning to
            // 100% removes the dimmer entirely.
            usesSoftwareDimming = true
            level = softwareLevel.isFinite ? min(1, max(0.25, softwareLevel)) : 1
        }
    }
}
