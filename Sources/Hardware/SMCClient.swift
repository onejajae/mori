import Foundation
import IOKit

// Mac17,2 AppleSMC user client, selector 2. Keep the 80-byte message separate
// from Swift's object layout. Word offsets are also exercised by the C/Rust
// measurement tools. Four-character tags are numbers, payloads are native bytes.
struct SMCMessage {
    static let byteCount = 80
    var words: [20 of UInt32] = .init(repeating: 0)

    init(key: UInt32 = 0, command: UInt8 = 0, size: UInt32 = 0, payload: UInt32 = 0) {
        words[0] = key
        words[7] = size
        words[10] = UInt32(command) << 16
        words[12] = payload
    }

    var key: UInt32 { words[0] }
    var size: UInt32 { words[7] }
    var format: UInt32 { words[8] }
    var status: UInt8 { UInt8(truncatingIfNeeded: words[10]) }
    var command: UInt8 { UInt8(truncatingIfNeeded: words[10] >> 16) }
    var payload: UInt32 { words[12] }

    static func identifier(_ name: String) -> UInt32? {
        var name = name
        return name.withUTF8 { bytes in
            guard bytes.count == 4, bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
            return UInt32(bigEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(as: UInt32.self))
        }
    }
}

enum SMCFailure: Error, CustomStringConvertible {
    case unavailable, malformed, unsupported, missing
    case transport(kern_return_t)
    case device(UInt8)

    var description: String {
        switch self {
        case .unavailable: "AppleSMC unavailable"
        case .malformed: "Invalid SMC message"
        case .unsupported: "Unexpected SMC format"
        case .missing: "Missing SMC key"
        case .transport(let result): String(format: "IOKit 0x%08X", result)
        case .device(let status): String(format: "SMC 0x%02X", status)
        }
    }
}

private final class SMCPort {
    private var handle: io_connect_t = 0

    deinit {
        if handle != 0 { IOServiceClose(handle) }
    }

    private func connect() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCFailure.unavailable }
        defer { IOObjectRelease(service) }
        var port: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &port)
        guard result == KERN_SUCCESS else { throw SMCFailure.transport(result) }
        handle = port
    }

    func send(_ message: SMCMessage) throws -> SMCMessage {
        #if !FAN_SERVICE
        // Even a test build containing the fan policy can only read real hardware.
        guard message.command == 5 || message.command == 9 else { throw SMCFailure.unsupported }
        #endif
        if handle == 0 { try connect() }
        var reply = SMCMessage()
        var count = SMCMessage.byteCount
        let result = withUnsafeBytes(of: message.words) { request in
            withUnsafeMutableBytes(of: &reply.words) { response in
                IOConnectCallStructMethod(handle, 2, request.baseAddress, request.count, response.baseAddress, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            IOServiceClose(handle)
            handle = 0
            throw SMCFailure.transport(result)
        }
        guard count == SMCMessage.byteCount else { throw SMCFailure.malformed }
        return reply
    }
}

// Each sampler or serial fan controller owns a separate connection and cache.
final class SMCClient {
    typealias Exchange = (SMCMessage) throws -> SMCMessage

    enum Format: UInt32 {
        case byte = 0x75693820   // ui8
        case float = 0x666c7420  // flt

        var size: UInt32 { self == .byte ? 1 : 4 }

        func decode(_ bits: UInt32) throws -> Double {
            switch self {
            case .byte: return Double(bits & 0xff)
            case .float:
                let value = Float(bitPattern: bits)
                guard value.isFinite else { throw SMCFailure.malformed }
                return Double(value)
            }
        }
    }

    private let exchange: Exchange
    private var formats: [UInt32: Format] = [:]

    init(exchange: @escaping Exchange) { self.exchange = exchange }
    convenience init() { self.init(exchange: SMCPort().send) }

    private func send(_ message: SMCMessage) throws -> SMCMessage {
        do { return try exchange(message) }
        catch {
            // The next call can open a new port. Never reuse a verified write
            // format from the previous connection.
            formats.removeAll(keepingCapacity: true)
            throw error
        }
    }

    private func format(for key: UInt32) throws -> Format {
        let info = try send(SMCMessage(key: key, command: 9))
        // Only an explicit metadata miss allows the display to skip later samples.
        if info.status == 0x84 { throw SMCFailure.missing }
        guard info.status == 0 else { throw SMCFailure.device(info.status) }
        guard let format = Format(rawValue: info.format), format.size == info.size else {
            throw SMCFailure.unsupported
        }
        return format
    }

    func read(_ name: String, as expected: Format) throws -> Double {
        guard let key = SMCMessage.identifier(name) else { throw SMCFailure.malformed }
        do {
            let cached = formats[key]
            let type = try cached ?? format(for: key)
            guard type == expected else { throw SMCFailure.unsupported }
            let reply = try send(SMCMessage(key: key, command: 5, size: type.size))
            guard reply.status == 0 else { throw SMCFailure.device(reply.status) }
            let value = try type.decode(reply.payload)
            if cached == nil { formats[key] = type }
            return value
        } catch {
            formats.removeValue(forKey: key)
            throw error
        }
    }

    func sensorReading(_ name: String) -> (value: Double?, missing: Bool) {
        let byte = name == Hardware.Key.fanMode || name == Hardware.Key.fanCount
        do { return (try read(name, as: byte ? .byte : .float), false) }
        catch SMCFailure.missing { return (nil, true) }
        catch { return (nil, false) }
    }

    func getValue(_ name: String) -> Double? { sensorReading(name).value }

    #if FAN_SERVICE || SMC_TESTS
    // The service exposes no arbitrary key or byte writes. Require a successful
    // typed read on this connection before changing either fan register.
    enum FanUpdate {
        case mode(FanMode)
        case target(Int, FanPolicy)
    }

    func apply(_ update: FanUpdate) throws {
        let name: String, type: Format, data: UInt32
        switch update {
        case .mode(let mode):
            guard mode == .automatic || mode == .forced else { throw SMCFailure.unsupported }
            (name, type, data) = (Hardware.Key.fanMode, .byte, UInt32(mode.rawValue))
        case .target(let rpm, let policy):
            guard policy.limits.contains(rpm) else { throw SMCFailure.unsupported }
            (name, type, data) = (Hardware.Key.fanTarget, .float, Float(rpm).bitPattern)
        }
        guard let key = SMCMessage.identifier(name), formats[key] == type else { throw SMCFailure.unsupported }
        let reply = try send(SMCMessage(key: key, command: 6, size: type.size, payload: data))
        guard reply.status == 0 else {
            formats.removeValue(forKey: key)
            throw SMCFailure.device(reply.status)
        }
    }
    #endif
}
