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

    func process(_ event: CGEvent, payload: CFTypeRef?) {
        if let payload, devices.isTrackpad(IOHIDEventGetSenderID(payload)) { return }
        // HID scroll fields 0x60000 and 0x60001 are X and Y respectively.
        // Quartz numbers the vertical axis first.
        reverse(event, payload, lines: .scrollWheelEventDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1,
                pixels: .scrollWheelEventPointDeltaAxis1, hid: 0x60001)
        reverse(event, payload, lines: .scrollWheelEventDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2,
                pixels: .scrollWheelEventPointDeltaAxis2, hid: 0x60000)
    }

    private func reverse(_ event: CGEvent, _ payload: CFTypeRef?, lines: CGEventField,
                         fixed: CGEventField, pixels: CGEventField, hid: UInt32) {
        // Writing a line count regenerates the other units. Preserve the system's
        // exact 16.16 value and accelerated pixel distance before doing that.
        let fine = event.getIntegerValueField(fixed)
        let distance = event.getIntegerValueField(pixels)
        let raw = payload.map { IOHIDEventGetFloatValue($0, hid) }
        event.setIntegerValueField(lines, value: 0 &- event.getIntegerValueField(lines))
        event.setIntegerValueField(fixed, value: 0 &- fine)
        event.setIntegerValueField(pixels, value: 0 &- distance)
        if let payload, let raw { IOHIDEventSetFloatValue(payload, hid, -raw) }
    }
}
