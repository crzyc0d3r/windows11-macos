import AppKit
import IOKit.hid
import IOKit.hidsystem
import Win11ShellCore

/// Device notifications only. Keystrokes stay in CustomKeyboardEngine.
@MainActor
final class KeyboardLayoutController {
    private let queue = DispatchQueue(label: "com.hackedple.win11shell.keyboard-layout")
    private var manager: IOHIDManager?
    private var pending: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?

    func start() {
        guard manager == nil else { return }
        let watcher = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        manager = watcher
        IOHIDManagerSetDeviceMatching(watcher, ["PrimaryUsagePage": 1, "PrimaryUsage": 6] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(watcher, { context, _, _, _ in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<KeyboardLayoutController>.fromOpaque(context).takeUnretainedValue().scheduleUpdate()
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(watcher, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleUpdate() }
        }
        scheduleUpdate()
    }

    private func scheduleUpdate() {
        guard manager != nil else { return }
        // A newly connected device can precede its keyboard event service.
        pending?.cancel()
        let work = DispatchWorkItem { Self.update(enabled: true) }
        pending = work
        queue.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    func stop() {
        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
        self.manager = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        pending?.cancel()
        pending = nil
        // Finish any in-flight update before removing the swap.
        queue.sync { Self.update(enabled: false) }
    }

    nonisolated static func update(enabled: Bool) {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
        let key = "UserKeyMapping" as CFString
        for service in services {
            func property(_ name: String) -> Int? {
                (IOHIDServiceClientCopyProperty(service, name as CFString) as? NSNumber)?.intValue
            }
            guard HIDMappingGenerator.targetsKeyboard(
                usagePage: property("PrimaryUsagePage"), usage: property("PrimaryUsage"),
                builtIn: property("Built-In") == 1, vendorID: property("VendorID")
            ) else { continue }
            let value = IOHIDServiceClientCopyProperty(service, key)
            let current = value as? [[String: UInt64]]
            guard value == nil || current != nil,
                  let next = HIDMappingGenerator.updatedMappings(current ?? [], enabled: enabled) else { continue }
            if !IOHIDServiceClientSetProperty(service, key, next as CFArray) {
                ShellLogger.log("Could not update keyboard Option/Command mapping")
            }
        }
    }
}
