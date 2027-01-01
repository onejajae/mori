import CoreGraphics
import Foundation

@MainActor protocol ScrollTap: AnyObject {
    var isActive: Bool { get set }
}

// One main-run-loop registration per enabled period. The callback never posts
// another event, so timestamps, modifiers, momentum and the original target stay intact.
@MainActor final class ScrollEventTap: ScrollTap {
    private var registration: (port: CFMachPort, source: CFRunLoopSource)?
    private var devices = ScrollDevices()

    var isActive: Bool {
        get { registration != nil }
        set {
            guard newValue != isActive else { return }
            if newValue { install() } else { invalidate() }
        }
    }

    isolated deinit { invalidate() }

    private func install() {
        guard MoriHasScrollHID(), let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.scrollWheel.rawValue,
            callback: { _, type, event, context in
                if let context {
                    let tap = Unmanaged<ScrollEventTap>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated { tap.receive(type, event) }
                }
                return .passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return
        }
        registration = (port, source)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func invalidate() {
        guard let registration else { return }
        CFRunLoopSourceInvalidate(registration.source)
        CFMachPortInvalidate(registration.port)
        self.registration = nil
        devices = ScrollDevices()
    }

    func receive(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .scrollWheel:
            process(event, payload: CGEventCopyIOHIDEvent(event))
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = registration?.port, !CGEvent.tapIsEnabled(tap: port) {
                CGEvent.tapEnable(tap: port, enable: true)
            }
        default: break
        }
    }

    private static let linesPerNotch: Int64 = 3

    // Quartz numbers the vertical axis first. The HID scroll report starts with X.
    private struct Axis {
        let lines, fixed, pixels, raw, accelerated: CGEventField
        let hid: UInt32

        static let vertical = Axis(lines: .scrollWheelEventDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1,
                                   pixels: .scrollWheelEventPointDeltaAxis1, raw: .scrollWheelEventRawDeltaAxis1,
                                   accelerated: .scrollWheelEventAcceleratedDeltaAxis1, hid: 0x60001)
        static let horizontal = Axis(lines: .scrollWheelEventDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2,
                                     pixels: .scrollWheelEventPointDeltaAxis2, raw: .scrollWheelEventRawDeltaAxis2,
                                     accelerated: .scrollWheelEventAcceleratedDeltaAxis2, hid: 0x60000)
    }

    func process(_ event: CGEvent, payload: CFTypeRef?) {
        if let payload, devices.isTrackpad(IOHIDEventGetSenderID(payload)) { return }
        // Keep continuous gestures and modifier-based zoom at their original sensitivity.
        let stepped = event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 &&
            event.flags.isDisjoint(with: [.maskControl, .maskCommand])
        // With Shift, Quartz can route vertical wheel input to X while the
        // underlying device still reports Y. Read it before changing either axis.
        var shifted: Double = 0
        if stepped && event.flags.contains(.maskShift) && event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0 {
            shifted = event.getDoubleValueField(Axis.vertical.raw)
            if shifted == 0, let payload { shifted = IOHIDEventGetFloatValue(payload, Axis.vertical.hid) }
        }
        reverse(.vertical, event, payload, stepped: stepped)
        reverse(.horizontal, event, payload, stepped: stepped, shifted: shifted)
    }

    private func reverse(_ axis: Axis, _ event: CGEvent, _ payload: CFTypeRef?,
                         stepped: Bool, shifted: Double = 0) {
        let lines = event.getIntegerValueField(axis.lines)
        let fine = event.getIntegerValueField(axis.fixed)
        let pixels = event.getIntegerValueField(axis.pixels)
        let native = payload.map { IOHIDEventGetFloatValue($0, axis.hid) } ?? 0
        let raw = stepped ? event.getDoubleValueField(axis.raw) : 0
        var ticks = raw
        if ticks == 0 { ticks = native }
        if ticks == 0 { ticks = shifted }
        if ticks == 0 { ticks = Double(lines) } // Synthetic line events can lack both raw fields.
        let direction = lines != 0 ? lines : (fine != 0 ? fine : pixels)

        // Use the pre-acceleration magnitude, but follow the delivered direction
        // so Natural Scrolling and Shift keep working. Raw units stay in notches.
        if stepped, direction != 0, let count = Int64(exactly: abs(ticks)), count > 0 {
            let limit = Int64(Int16.max) / Self.linesPerNotch
            let distance = min(count, limit) * (direction > 0 ? -Self.linesPerNotch : Self.linesPerNotch)
            event.setIntegerValueField(axis.lines, value: distance)
            event.setDoubleValueField(axis.fixed, value: Double(distance))
            // Match a Quartz line event, including apps that read point deltas.
            event.setIntegerValueField(axis.pixels, value: distance * 10)
            event.setDoubleValueField(axis.accelerated, value: Double(distance))
        } else {
            // The line setter also regenerates the other units. Restore the exact
            // 16.16 and pixel distances for continuous and fractional input.
            event.setIntegerValueField(axis.lines, value: 0 &- lines)
            event.setIntegerValueField(axis.fixed, value: 0 &- fine)
            event.setIntegerValueField(axis.pixels, value: 0 &- pixels)
            if raw != 0 {
                event.setDoubleValueField(axis.accelerated, value: -event.getDoubleValueField(axis.accelerated))
            }
        }
        if raw != 0 { event.setDoubleValueField(axis.raw, value: -raw) }
        if let payload { IOHIDEventSetFloatValue(payload, axis.hid, -native) }
    }
}
