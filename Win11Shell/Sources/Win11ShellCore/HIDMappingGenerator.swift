import Foundation

public enum HIDMappingGenerator {
    /// USB HID usage IDs for left/right Option and Command modifiers (Usage Page 0x07).
    private static let leftOptionUsage: UInt64 = 0x7000000E2
    private static let leftCommandUsage: UInt64 = 0x7000000E3
    private static let rightOptionUsage: UInt64 = 0x7000000E6
    private static let rightCommandUsage: UInt64 = 0x7000000E7

    private static let source = "HIDKeyboardModifierMappingSrc"
    private static let destination = "HIDKeyboardModifierMappingDst"
    private static let swap: [[String: UInt64]] = [
        [source: leftOptionUsage, destination: leftCommandUsage],
        [source: leftCommandUsage, destination: leftOptionUsage],
        [source: rightOptionUsage, destination: rightCommandUsage],
        [source: rightCommandUsage, destination: rightOptionUsage]
    ]

    public static func targetsKeyboard(usagePage: Int?, usage: Int?, builtIn: Bool, vendorID: Int?) -> Bool {
        usagePage == 1 && usage == 6 && (builtIn || vendorID == 0x05ac)
    }

    /// Preserve unrelated remaps. Leave a conflicting custom modifier layout alone.
    public static func updatedMappings(_ current: [[String: UInt64]], enabled: Bool) -> [[String: UInt64]]? {
        if enabled {
            let modifiers = Set(swap.compactMap { $0[source] })
            guard !current.contains(where: {
                modifiers.contains($0[source] ?? 0) || modifiers.contains($0[destination] ?? 0)
            }) else { return nil }
            return current + swap
        }
        guard swap.allSatisfy(current.contains) else { return nil }
        return current.filter { !swap.contains($0) }
    }

    /// Retain the original JSON output for command-line hidutil clients.
    public static func builtInSwapPropertyJSON() -> String {
        let payload: [String: Any] = ["UserKeyMapping": swap]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else {
            return #"{"UserKeyMapping":[]}"#
        }
        return json
    }

    /// macOS `hidutil` property JSON that clears custom `UserKeyMapping` overrides.
    public static func resetPropertyJSON() -> String {
        #"{"UserKeyMapping":[]}"#
    }

    /// macOS `hidutil` `--matching` JSON targeting built-in Apple HID devices.
    public static func builtInMatchingJSON() -> String {
        #"{"Built-In":true}"#
    }
}
