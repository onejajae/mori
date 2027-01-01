// Exercise the production filter with in-memory events only. Never install a
// system tap, post events or request access from a test executable.
import AppKit
import IOKit.hidsystem

let checks = Checks()
let filter = ScrollEventTap()

func wheel(_ unit: CGScrollEventUnit, _ y: Int32, _ x: Int32) -> CGEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 3,
                        wheel1: y, wheel2: x, wheel3: 7)!
    event.flags = []
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: unit == .pixel ? 1 : 0)
    event.setIntegerValueField(.scrollWheelEventScrollCount, value: 4)
    if unit == .pixel {
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1)
    }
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

checks.run("fixed wheel steps") {
    checks.check(MoriHasScrollHID(), "HID entry points available")
    for (y, x): (Int32, Int32) in [(1, 0), (0, -1), (-4, 9), (0, 0), (110, -75)] {
        let event = wheel(.line, y, x)
        let reference = wheel(.line, -3 * y, -3 * x)
        let before = metadata.map(event.getIntegerValueField)
        let time = event.timestamp
        filter.receive(.scrollWheel, event)
        checks.check(distances.map(event.getIntegerValueField) == distances.map(reference.getIntegerValueField),
                     "three lines per tick on both axes without a HID report")
        let ns = try checks.require(NSEvent(cgEvent: event), "AppKit wheel event")
        checks.check(!ns.hasPreciseScrollingDeltas && ns.scrollingDeltaY == CGFloat(-3 * y) &&
                     ns.scrollingDeltaX == CGFloat(-3 * x), "AppKit reads the intended line count")
        checks.check(metadata.map(event.getIntegerValueField) == before && event.timestamp == time,
                     "preserve scroll count, phases, timestamp and axis 3")
    }
}

checks.run("wheel acceleration and grouping") {
    for delivered: Int32 in [1, 3, 9, 13] {
        let event = wheel(.line, delivered, 0)
        event.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: -1)
        event.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1, value: Double(delivered))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(delivered) - 0.97)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delivered) * 17)
        filter.receive(.scrollWheel, event)
        checks.check(distances.map(event.getIntegerValueField) == [-3, 0, -3 << 16, 0, -30, 0],
                     "one tick stays three lines at any speed")
        checks.check(event.getDoubleValueField(.scrollWheelEventRawDeltaAxis1) == 1 &&
                     event.getDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1) == -3,
                     "raw units remain ticks while the accelerated delta follows the line distance")
    }

    let report = try checks.require(IOHIDEventCreateScrollEvent(nil, 0, -1, 2, 0, 0), "multi-notch report")
    let event = wheel(.line, -12, 5)
    filter.process(event, payload: report)
    checks.check(distances.map(event.getIntegerValueField) == [6, -3, 6 << 16, -3 << 16, 60, -30],
                 "count grouped notches, keep the macOS direction on each axis before inversion")
    checks.check(IOHIDEventGetFloatValue(report, 0x60000) == 1 && IOHIDEventGetFloatValue(report, 0x60001) == -2,
                 "reverse physical input without scaling its notch count")
    let shifted = wheel(.line, 0, -8)
    shifted.flags = .maskShift
    let vertical = try checks.require(IOHIDEventCreateScrollEvent(nil, 0, 0, 1, 0, 0), "vertical report")
    filter.process(shifted, payload: vertical)
    checks.check(distances.map(shifted.getIntegerValueField) == [0, 3, 0, 3 << 16, 0, 30] &&
                 shifted.flags == .maskShift, "Shift-wheel stays horizontal without introducing vertical movement")
    let subtle = wheel(.line, 0, 0)
    subtle.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: 1)
    subtle.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -0.002)
    filter.receive(.scrollWheel, subtle)
    checks.check(subtle.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 3,
                 "a first notch below one line still uses the delivered direction")
}

checks.run("continuous and precision input") {
    for (y, x): (Int32, Int32) in [(1, 0), (0, -1), (-4, 9), (0, 0), (110, -75)] {
        let event = wheel(.pixel, y, x)
        event.flags = [.maskShift, .maskAlternate]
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
    for modifier in [CGEventFlags.maskCommand, .maskControl] {
        let event = wheel(.line, 1, 0)
        event.flags = modifier
        filter.receive(.scrollWheel, event)
        checks.check(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -1 && event.flags == modifier,
                     "preserve sensitivity for zoom shortcuts")
    }
    let precise = wheel(.line, -1, 0)
    precise.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: -0.25)
    precise.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1, value: -0.5)
    precise.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -0.25)
    filter.receive(.scrollWheel, precise)
    checks.check(precise.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 0.25 &&
                 precise.getDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1) == 0.5,
                 "fractional wheel steps are not promoted to full notches")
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
        let single = try checks.require(IOHIDEventCreateScrollEvent(nil, 0, 0, 1, 0, 0), "one notch")
        IOHIDEventSetSenderID(single, id)
        let first = wheel(.line, 1, 0)
        first.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.0625)
        first.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 1)
        let original = distances.map(first.getIntegerValueField)
        filter.process(first, payload: single)
        checks.check(distances.map(first.getIntegerValueField) == (pad ? original : [-3, 0, -3 << 16, 0, -30, 0]),
                     "the first notch moves three lines, trackpads always pass through")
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
