// Exercise the production filter with in-memory events only. Never install a
// system tap, post events or request access from a test executable.
import AppKit
import IOKit.hidsystem

let checks = Checks()
let filter = ScrollEventTap()

func wheel(_ unit: CGScrollEventUnit, _ y: Int32, _ x: Int32) -> CGEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 3,
                        wheel1: y, wheel2: x, wheel3: 7)!
    event.flags = [.maskShift, .maskAlternate]
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: unit == .pixel ? 1 : 0)
    event.setIntegerValueField(.scrollWheelEventScrollCount, value: 4)
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1)
    return event
}

let distances: [CGEventField] = [
    .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
    .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
    .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2
]
let metadata: [CGEventField] = [
    .scrollWheelEventScrollCount, .scrollWheelEventScrollPhase, .scrollWheelEventMomentumPhase,
    .scrollWheelEventIsContinuous, .scrollWheelEventDeltaAxis3
]

checks.run("system wheel distances") {
    checks.check(MoriHasScrollHID(), "HID entry points available")
    for unit in [CGScrollEventUnit.line, .pixel] {
        for (y, x): (Int32, Int32) in [(1, 0), (0, -1), (-4, 9), (0, 0), (110, -75)] {
            let event = wheel(unit, y, x)
            // Simulate acceleration that can't be reconstructed from a line count.
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(y) / 7)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(x) / 11)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(y) * 13)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(x) * 21)
            let original = distances.map(event.getIntegerValueField)
            let untouched = metadata.map(event.getIntegerValueField)
            let time = event.timestamp
            filter.receive(.scrollWheel, event)
            checks.check(distances.map(event.getIntegerValueField) == original.map { -$0 }, "reverse both axes exactly")
            checks.check(metadata.map(event.getIntegerValueField) == untouched, "preserve scroll phases and axis 3")
            checks.check(event.timestamp == time && event.flags == [.maskShift, .maskAlternate], "preserve time and modifiers")
            filter.receive(.scrollWheel, event)
            checks.check(distances.map(event.getIntegerValueField) == original, "lossless round trip")
        }
    }
}

checks.run("tap notifications") {
    let event = wheel(.line, 1, -1)
    let before = distances.map(event.getIntegerValueField)
    for type in [CGEventType.mouseMoved, .tapDisabledByTimeout, .tapDisabledByUserInput] {
        filter.receive(type, event)
        checks.check(distances.map(event.getIntegerValueField) == before && !filter.isActive,
                     "ignore non-scroll input and never restart a stopped tap")
    }
}

@MainActor func checkReport(sender: UInt64, trackpad: Bool) throws {
    let report = try checks.require(IOHIDEventCreateScrollEvent(nil, 0, 5.75, -2.5, 4.125, 0), "local HID report")
    IOHIDEventSetSenderID(report, sender)
    let event = wheel(.pixel, -2, 5)
    let before = distances.map(event.getIntegerValueField)
    filter.process(event, payload: report)
    let sign: Double = trackpad ? 1 : -1
    checks.check(distances.map(event.getIntegerValueField) == (trackpad ? before : before.map { -$0 }),
                 "route continuous input by sender")
    checks.check(IOHIDEventGetFloatValue(report, 0x60000) == 5.75 * sign &&
                 IOHIDEventGetFloatValue(report, 0x60001) == -2.5 * sign,
                 "native HID distances agree with Quartz")
    checks.check(IOHIDEventGetFloatValue(report, 0x60002) == 4.125 && IOHIDEventGetSenderID(report) == sender,
                 "preserve depth and identity")
}

checks.run("unidentified wheel") {
    try checkReport(sender: 0, trackpad: false)
    try checkReport(sender: UInt64.max - 1, trackpad: false)
}

checks.run("local and mirrored service lookup") {
    var devices = ScrollDevices()
    var iterator: io_iterator_t = 0
    let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"), &iterator)
    checks.check(result == KERN_SUCCESS, "enumerate local HID services")
    guard result == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iterator) }
    while case let service = IOIteratorNext(iterator), service != 0 {
        defer { IOObjectRelease(service) }
        let profile = IORegistryEntryCreateCFProperty(service, "HIDScrollAccelerationType" as CFString, nil, 0)
        guard let name = profile?.takeRetainedValue() as? String,
              ["HIDMouseScrollAcceleration", "HIDTrackpadScrollAcceleration"].contains(name) else { continue }
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
        let pad = name == "HIDTrackpadScrollAcceleration"
        checks.check(devices.isTrackpad(id) == pad, "local sender classification")
        checks.check(devices.isTrackpad(id) == pad, "repeat lookup")
        try checkReport(sender: id, trackpad: pad)
        print("Matched local", pad ? "trackpad" : "mouse")
    }

    // Exercise the same service-list lookup used for Universal Control. A HID
    // client and its IORegistry parent may have different IDs on this Mac.
    let client = IOHIDEventSystemClientCreateSimpleClient(nil)
    let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
    for service in services {
        guard let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber,
              let name = IOHIDServiceClientCopyProperty(service, "HIDScrollAccelerationType" as CFString) as? String,
              ["HIDMouseScrollAcceleration", "HIDTrackpadScrollAcceleration"].contains(name) else { continue }
        checks.check(devices.remoteTrackpad(id.uint64Value) == (name == "HIDTrackpadScrollAcceleration"),
                     "HID service lookup by sender")
    }
}

checks.finish("scroll")
