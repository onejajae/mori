import Foundation
import IOKit

@MainActor protocol MouseMonitoring: AnyObject {
    func start(_ changed: @escaping (Bool) -> Void)
    func stop()
}

// Observe registry changes without opening devices or reading input reports.
@MainActor final class MouseMonitor: MouseMonitoring {
    private var port: IONotificationPortRef?
    private var added: io_iterator_t = 0
    private var removed: io_iterator_t = 0
    private var mice = Set<UInt64>()
    private var changed: ((Bool) -> Void)?

    // IOKit matches either property dictionary before waking the app.
    private static let matching = [
        "IOProviderClass": "IOHIDEventService",
        "IOPropertyMatch": [
            ["PrimaryUsagePage": 1, "PrimaryUsage": 2],
            ["HIDScrollAccelerationType": "HIDMouseScrollAcceleration"]
        ] as [[String: Any]]
    ] as CFDictionary

    func start(_ changed: @escaping (Bool) -> Void) {
        stop()
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else { return }
            let monitor = Unmanaged<MouseMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.drain(iterator) }
        }
        // Arm termination first so an unplug during initial enumeration isn't lost.
        guard IOServiceAddMatchingNotification(port, kIOTerminatedNotification,
            Self.matching, callback, context, &removed) == KERN_SUCCESS else {
            stop()
            return
        }
        drain(removed)
        guard IOServiceAddMatchingNotification(port, kIOFirstMatchNotification,
            Self.matching, callback, context, &added) == KERN_SUCCESS else {
            stop()
            return
        }
        self.changed = changed
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        drain(added)
    }

    func stop() {
        changed = nil
        if added != 0 { IOObjectRelease(added); added = 0 }
        if removed != 0 { IOObjectRelease(removed); removed = 0 }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        mice.removeAll()
    }

    isolated deinit { stop() }

    private func drain(_ iterator: io_iterator_t) {
        let wasEmpty = mice.isEmpty
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            if iterator == removed {
                mice.remove(id)
            } else if Self.isMouse({ key in
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }) {
                mice.insert(id)
            }
        }
        if wasEmpty != mice.isEmpty { changed?(!mice.isEmpty) }
    }

    nonisolated static func isMouse(_ property: (String) -> Any?) -> Bool {
        // Apple trackpads also advertise Generic Desktop / Mouse (1, 2).
        let scroll = property("HIDScrollAccelerationType") as? String
        guard scroll == "HIDMouseScrollAcceleration" ||
                (property("PrimaryUsagePage") as? Int == 1 && property("PrimaryUsage") as? Int == 2)
        else { return false }
        guard property("Built-In") as? Bool != true, property("VirtualHIDevice") as? Bool != true,
              property("Transport") as? String != "Virtual",
              scroll != "HIDTrackpadScrollAcceleration",
              property("HIDPointerAccelerationType") as? String != "HIDTrackpadAcceleration",
              (property("Product") as? String)?.localizedCaseInsensitiveContains("trackpad") != true
        else { return false }
        let usages = property("DeviceUsagePairs") as? [[String: Int]] ?? []
        return !usages.contains { $0["DeviceUsagePage"] == 13 && $0["DeviceUsage"] == 5 }
    }
}
