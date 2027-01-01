#if SMC_TESTS
import Foundation

// In-memory replies exercise the same packet layout as the service. No call to
// the real port is possible through this transport.
private final class SimulatedSMC {
    private static let mode: UInt32 = 0x46306d64   // F0md
    private static let target: UInt32 = 0x46305467 // F0Tg
    var mode: UInt32 = 0
    var target: Float = 0
    var failTarget = false
    var ignoreMode = false
    var wrongFormat = false
    var writes: [SMCMessage] = []

    func reply(_ request: SMCMessage) throws -> SMCMessage {
        var response = SMCMessage()
        let isMode = request.key == Self.mode
        switch request.command {
        case 9:
            let byte = isMode || (wrongFormat && request.key == Self.target)
            response.words[7] = byte ? 1 : 4
            response.words[8] = byte ? 0x75693820 : 0x666c7420
        case 5:
            switch request.key {
            case 0x46304d6e: response.words[12] = Float(2317).bitPattern
            case 0x46304d78: response.words[12] = Float(6550).bitPattern
            case Self.mode: response.words[12] = mode
            case Self.target: response.words[12] = target.bitPattern
            default: throw SMCFailure.unsupported
            }
        case 6:
            writes.append(request)
            switch (request.key, request.size) {
            case (Self.mode, 1):
                if !ignoreMode { mode = request.payload }
            case (Self.target, 4) where mode == 1:
                if failTarget { response.words[10] = 0x01 }
                else { target = Float(bitPattern: request.payload) }
            default: throw SMCFailure.unsupported
            }
        default: throw SMCFailure.unsupported
        }
        return response
    }
}

extension Checks {
    func smc() {
        run("SMC messages") {
            let key = try require(SMCMessage.identifier("F0Tg"), "target key")
            check(key == 0x46305467 && SMCMessage.identifier("ui8 ") == 0x75693820, "four-byte tags")
            for bad in ["", "FFF", "F1234", "é12", "a\u{0}bc"] {
                check(SMCMessage.identifier(bad) == nil, "reject malformed key")
            }
            let request = SMCMessage(key: key, command: 5, size: 4)
            withUnsafeBytes(of: request.words) { bytes in
                check(bytes.count == 80 && bytes[28] == 4 && bytes[40] == 0 && bytes[42] == 5, "SMC read layout")
                check(bytes[48...].allSatisfy { $0 == 0 }, "read requests carry no data")
            }
            let byte = try SMCClient.Format.byte.decode(0x12340003)
            let zero = try SMCClient.Format.float.decode(0)
            let sample = try SMCClient.Format.float.decode(0x422a0000)
            check(byte == 3 && zero == 0 && sample == 42.5, "byte, stopped fan and fractional temperature")
            for value: Float in [.infinity, -.infinity, .nan] {
                check((try? SMCClient.Format.float.decode(value.bitPattern)) == nil, "ignore non-finite readings")
            }
        }
        run("SMC metadata and failures") {
            var calls: [UInt8] = []
            var infoStatus: UInt32 = 0x84
            var valueStatus: UInt32 = 0
            var size: UInt32 = 4
            var format: UInt32 = 0x666c7420
            var disconnected = false
            let sensor = SMCClient { request in
                calls.append(request.command)
                if disconnected { throw SMCFailure.unavailable }
                var reply = SMCMessage()
                if request.command == 9 {
                    reply.words[7] = size
                    reply.words[8] = format
                    reply.words[10] = infoStatus
                } else {
                    reply.words[10] = valueStatus
                    reply.words[12] = 0x422a0000
                }
                return reply
            }
            let key = Hardware.Key.systemPower
            check(sensor.sensorReading(key).missing && calls == [9], "missing metadata is definitive")
            infoStatus = 1
            check(sensor.sensorReading(key) == (nil, false), "firmware errors are transient")
            infoStatus = 0
            size = 33
            check(sensor.getValue(key) == nil && calls.last == 9, "reject bad length before requesting data")
            size = 4
            format = 0
            check(sensor.getValue(key) == nil && calls.last == 9, "reject unrecognized types")
            format = 0x666c7420
            calls.removeAll()
            check(sensor.getValue(key) == 42.5 && sensor.getValue(key) == 42.5 && calls == [9, 5, 5],
                  "reuse a validated channel")
            valueStatus = 0x84
            check(sensor.sensorReading(key) == (nil, false), "a data miss must not suppress future probes")
            valueStatus = 0
            calls.removeAll()
            check(sensor.getValue(key) == 42.5 && calls == [9, 5], "probe again after failure")
            disconnected = true
            check(sensor.sensorReading(key) == (nil, false), "transport errors are transient")
            disconnected = false
            calls.removeAll()
            check(sensor.getValue(key) == 42.5 && calls == [9, 5], "recover after disconnect")
        }
        run("single fan hardware adapter") {
            let device = SimulatedSMC()
            let bus = SMCClient(exchange: device.reply)
            let fan = SingleFan(bus: bus)
            check((try? bus.apply(.mode(.forced))) == nil && device.writes.isEmpty, "validate mode before writing")
            check(!fan.setManualTarget(2316) && !fan.setManualTarget(6551) && device.writes.isEmpty, "hardware limits")
            device.wrongFormat = true
            check(!fan.setManualTarget(3500) && device.writes.isEmpty, "validate target before forcing mode")
            device.wrongFormat = false
            device.mode = 3
            check(fan.useSystemFan() && device.writes.isEmpty, "leave automatic firmware control alone")
            check(fan.setManualTarget(3500) && device.target == 3500 && device.mode == 1, "confirm manual mode and target")
            check(device.writes.map(\.size) == [1, 4] && device.writes.map(\.payload) == [1, Float(3500).bitPattern],
                  "only write one mode byte and a native float")
            check(fan.setManualTarget(4000) && device.target == 4000 && device.writes.count == 3,
                  "adjusting speed does not reissue forced mode")
            check(fan.useSystemFan() && device.mode == 0, "release manual control")
            device.failTarget = true
            check(!fan.setManualTarget(3000) && fan.lastFanIssue.contains("F0Tg") &&
                  fan.lastFanIssue.contains("0x01"), "propagate a firmware refusal")
            check(fan.useSystemFan() && device.mode == 0, "recover from a partial transition")
            device.ignoreMode = true
            let count = device.writes.count
            check(!fan.setManualTarget(3000) && device.writes.count == count + 1 && device.mode == 0,
                  "never write a target before the mode acknowledgement")
        }
    }
}
#endif
