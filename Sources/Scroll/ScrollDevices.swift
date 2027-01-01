import Foundation
import IOKit.hidsystem

// The sender is a service ID for this connection, not a persistent device ID.
// Continuous scrolling alone cannot distinguish a Magic Mouse from a trackpad.
@MainActor struct ScrollDevices {
    private enum Route {
        case trackpad, wheel
        case awaitingRegistration(until: ContinuousClock.Instant)
    }

    private var routes: [UInt64: Route] = [:]
    private var client: IOHIDEventSystemClient?
    private static let acceleration = "HIDScrollAccelerationType" as CFString
    private static let pad = "HIDTrackpadScrollAcceleration"

    mutating func isTrackpad(_ sender: UInt64) -> Bool {
        guard sender != 0 else { return false }
        switch routes[sender] {
        case .trackpad: return true
        case .wheel: return false
        case .awaitingRegistration(let until) where .now < until: return false
        default: break
        }

        // Bound memory across reconnects. A missed entry is cheap to repopulate.
        if routes.count >= 32 { routes.removeAll(keepingCapacity: true) }
        if let pad = Self.localTrackpad(sender) ?? remoteTrackpad(sender) {
            routes[sender] = pad ? .trackpad : .wheel
            return pad
        }
        // A sender can precede its HID registration. Retry only on a later scroll.
        routes[sender] = .awaitingRegistration(until: .now + .milliseconds(250))
        return false
    }

    private static func localTrackpad(_ sender: UInt64) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let profile = IORegistryEntryCreateCFProperty(service, acceleration, nil, 0)?.takeRetainedValue()
        if profile as? String == pad { return true }

        // Some Apple trackpads publish input through a child of the actual driver.
        let driver = "AppleMultitouchTrackpadHIDEventDriver"
        if IOObjectConformsTo(service, driver) != 0 { return true }
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        return IOObjectConformsTo(parent, driver) != 0
    }

    // Universal Control can expose a sender only through the HID service list.
    mutating func remoteTrackpad(_ sender: UInt64) -> Bool? {
        if client == nil { client = IOHIDEventSystemClientCreateSimpleClient(nil) }
        guard let client, let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient],
              let match = services.first(where: {
                  (IOHIDServiceClientGetRegistryID($0) as? NSNumber)?.uint64Value == sender
              }) else { return nil }
        return IOHIDServiceClientCopyProperty(match, Self.acceleration) as? String == Self.pad
    }
}
