// Adapted for Mori: allow zero readings, remove general writes and legacy fan control.
//
//  smc.swift
//  SMC
//
//  Created by Serhiy Mytrovtsiy on 25/05/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation
import IOKit

internal enum SMCDataType: String {
    case UI8 = "ui8 "
    case UI16 = "ui16"
    case UI32 = "ui32"
    case SP1E = "sp1e"
    case SP3C = "sp3c"
    case SP4B = "sp4b"
    case SP5A = "sp5a"
    case SPA5 = "spa5"
    case SP69 = "sp69"
    case SP78 = "sp78"
    case SP87 = "sp87"
    case SP96 = "sp96"
    case SPB4 = "spb4"
    case SPF0 = "spf0"
    case FLT = "flt "
    case FPE2 = "fpe2"
    case FP2E = "fp2e"
    case FDS = "{fds"
}

internal enum SMCKeys: UInt8 {
    case kernelIndex = 2
    case readBytes = 5
    case writeBytes = 6
    case readIndex = 8
    case readKeyInfo = 9
    case readPLimit = 11
    case readVers = 12
}

internal struct SMCKeyData_t {
    typealias SMCBytes_t = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8)
                            
    struct vers_t {
        var major: CUnsignedChar = 0
        var minor: CUnsignedChar = 0
        var build: CUnsignedChar = 0
        var reserved: CUnsignedChar = 0
        var release: CUnsignedShort = 0
    }
    
    struct LimitData_t {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }
    
    struct keyInfo_t {
        var dataSize: IOByteCount32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }
    
    var key: UInt32 = 0
    var vers = vers_t()
    var pLimitData = LimitData_t()
    var keyInfo = keyInfo_t()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                             UInt8(0), UInt8(0))
}

internal struct SMCVal_t {
    var key: String
    // Local read outcome, not part of the SMCKeyData_t wire format.
    var missingKey = false
    var dataSize: UInt32 = 0
    var dataType: String = ""
    var bytes: [UInt8] = Array(repeating: 0, count: 32)
    
    init(_ key: String) {
        self.key = key
    }
}

extension FourCharCode {
    init(fromString str: String) {
        precondition(str.count == 4)
        
        self = str.utf8.reduce(0) { sum, character in
            return sum << 8 | UInt32(character)
        }
    }
    
    func toString() -> String {
        return String(describing: UnicodeScalar(self >> 24 & 0xff)!) +
               String(describing: UnicodeScalar(self >> 16 & 0xff)!) +
               String(describing: UnicodeScalar(self >> 8  & 0xff)!) +
               String(describing: UnicodeScalar(self       & 0xff)!)
    }
}

extension UInt16 {
    init(bytes: (UInt8, UInt8)) {
        self = UInt16(bytes.0) << 8 | UInt16(bytes.1)
    }
}

extension UInt32 {
    init(bytes: (UInt8, UInt8, UInt8, UInt8)) {
        self = UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)
    }
}

extension Int {
    init(fromFPE2 bytes: (UInt8, UInt8)) {
        self = (Int(bytes.0) << 6) + (Int(bytes.1) >> 2)
    }
}

extension Float {
    init?(_ bytes: [UInt8]) {
        self = bytes.withUnsafeBytes {
            return $0.load(fromByteOffset: 0, as: Self.self)
        }
    }
    
    var bytes: [UInt8] {
        withUnsafeBytes(of: self, Array.init)
    }
}

public class SMC {
    public static let shared = SMC()
    private var conn: io_connect_t = 0
    private var _fanModeKeyIsLower: Bool?
    private let keyInfoLock = NSLock()
    private var keyInfoCache: [UInt32: SMCKeyData_t.keyInfo_t] = [:]
    
    public init() {
        var result: kern_return_t
        var iterator: io_iterator_t = 0
        let device: io_object_t
        
        let matchingDictionary: CFMutableDictionary = IOServiceMatching("AppleSMC")
        result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingDictionary, &iterator)
        if result != kIOReturnSuccess {
            print("Error IOServiceGetMatchingServices(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return
        }
        
        device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        if device == 0 {
            print("Error IOIteratorNext(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return
        }
        
        result = IOServiceOpen(device, mach_task_self_, 0, &self.conn)
        IOObjectRelease(device)
        if result != kIOReturnSuccess {
            print("Error IOServiceOpen(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return
        }
    }
    
    deinit {
        let result = self.close()
        if result != kIOReturnSuccess {
            print("error close smc connection: " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
        }
    }
    
    public func close() -> kern_return_t {
        self.keyInfoLock.lock()
        defer { self.keyInfoLock.unlock() }
        self.keyInfoCache.removeAll()
        return IOServiceClose(self.conn)
    }
    
    public func getValue(_ key: String) -> Double? {
        sensorReading(key).value
    }

    // Only an explicit key-info miss is safe for the display reader to cache.
    func sensorReading(_ key: String) -> (value: Double?, missing: Bool) {
        var val = SMCVal_t(key)
        let result = read(&val)
        if result == kIOReturnNotFound { return (nil, val.missingKey) }
        if result != kIOReturnSuccess {
            print("Error read(\(key)): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
            return (nil, false)
        }
        return (decode(val), false)
    }

    private func decode(_ val: SMCVal_t) -> Double? {
        if val.dataSize > 0 {
            switch val.dataType {
            case SMCDataType.UI8.rawValue:
                return Double(val.bytes[0])
            case SMCDataType.UI16.rawValue:
                return Double(UInt16(bytes: (val.bytes[0], val.bytes[1])))
            case SMCDataType.UI32.rawValue:
                return Double(UInt32(bytes: (val.bytes[0], val.bytes[1], val.bytes[2], val.bytes[3])))
            case SMCDataType.SP1E.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 16384)
            case SMCDataType.SP3C.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 4096)
            case SMCDataType.SP4B.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 2048)
            case SMCDataType.SP5A.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 1024)
            case SMCDataType.SP69.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 512)
            case SMCDataType.SP78.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 256)
            case SMCDataType.SP87.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 128)
            case SMCDataType.SP96.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 64)
            case SMCDataType.SPA5.rawValue:
                let result: Double = Double(UInt16(val.bytes[0]) * 256 + UInt16(val.bytes[1]))
                return Double(result / 32)
            case SMCDataType.SPB4.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return Double(intValue / 16)
            case SMCDataType.SPF0.rawValue:
                let intValue: Double = Double(Int(val.bytes[0]) * 256 + Int(val.bytes[1]))
                return intValue
            case SMCDataType.FLT.rawValue:
                let value: Float? = Float(val.bytes)
                if value != nil {
                    return Double(value!)
                }
                return nil
            case SMCDataType.FPE2.rawValue:
                return Double(Int(fromFPE2: (val.bytes[0], val.bytes[1])))
            default:
                return nil
            }
        }
        
        return nil
    }
    

    func compatibleFanKeys() -> Bool {
        var mode = SMCVal_t(Hardware.Key.fanMode)
        var target = SMCVal_t(Hardware.Key.fanTarget)
        return read(&mode) == kIOReturnSuccess && mode.dataSize == 1 &&
               read(&target) == kIOReturnSuccess && target.dataSize == 4 && target.dataType == "flt "
    }

    #if FAN_SERVICE
    // M5 single-fan path. Keep write errors distinct from delayed sensor readback.
    private(set) var lastFanIssue = ""
    private var firmwareResult: UInt8 = 0

    private func fanError(_ text: String) -> Bool {
        lastFanIssue = text
        NSLog("Mori Fan: %@", text)
        return false
    }

    private func writeFan(_ value: SMCVal_t) -> Bool {
        firmwareResult = 0
        let rc = write(value)
        guard rc == kIOReturnSuccess else {
            let code = firmwareResult != 0 ? String(format: "SMC 0x%02X", firmwareResult)
                                           : String(format: "IOKit 0x%08X", UInt32(bitPattern: rc))
            return fanError("\(value.key) 쓰기 실패 (\(code))")
        }
        return true
    }

    func setManualTarget(_ rpm: Int) -> Bool {
        lastFanIssue = ""
        guard let policy = FanPolicy(minimum: getValue(Hardware.Key.fanMinimum), maximum: getValue(Hardware.Key.fanMaximum)),
              policy.limits.contains(rpm) else {
            return fanError("회전수 범위 확인 실패")
        }
        var mode = SMCVal_t(Hardware.Key.fanMode)
        var target = SMCVal_t(Hardware.Key.fanTarget)
        guard read(&mode) == kIOReturnSuccess, mode.dataSize == 1 else {
            return fanError("팬 모드 읽기 실패 (F0md)")
        }
        guard read(&target) == kIOReturnSuccess, target.dataSize == 4, target.dataType == "flt " else {
            return fanError("목표 속도 읽기 실패 (F0Tg)")
        }
        if mode.bytes[0] != FanMode.forced.rawValue {
            mode.bytes[0] = FanMode.forced.rawValue
            guard writeFan(mode) else { return false }
            guard FanReadback.wait(attempts: 8, delay: 0.025, until: { FanMode(self.getValue(Hardware.Key.fanMode)) == .forced }) else {
                return fanError("수동 전환 확인 실패 (F0md)")
            }
        }
        target.bytes.replaceSubrange(0..<4, with: Float(rpm).bytes)
        guard writeFan(target) else { return false }

        // The sensor can still report its old value for several reads after a successful write.
        var actual: Double?
        var modeRead: Double?
        let confirmed = FanReadback.wait(attempts: 31, delay: 0.05) {
            modeRead = self.getValue(Hardware.Key.fanMode)
            actual = self.getValue(Hardware.Key.fanTarget)
            return FanReadback.matches(mode: modeRead, target: actual, request: rpm)
        }
        if !confirmed {
            let value = actual.map { String(format: "%.1f", $0) } ?? "–"
            let measured = getValue(Hardware.Key.fanSpeed).map { String(format: "%.1f", $0) } ?? "–"
            let state = modeRead.map { String(format: "%.0f", $0) } ?? "–"
            return fanError("목표 속도 확인 실패 (요청 \(rpm), 목표 \(value), 현재 \(measured) RPM, 모드 \(state))")
        }
        return true
    }

    func useSystemFan() -> Bool {
        var mode = SMCVal_t(Hardware.Key.fanMode)
        guard read(&mode) == kIOReturnSuccess, mode.dataSize == 1 else {
            return fanError("자동 복귀 중 팬 모드 확인 실패")
        }
        if FanMode(rawValue: mode.bytes[0])?.isAutomatic == true { return true }
        mode.bytes[0] = FanMode.automatic.rawValue
        guard writeFan(mode) else { return false }
        return FanReadback.wait(attempts: 11, delay: 0.025) {
            guard let current = self.getValue(Hardware.Key.fanMode) else { return false }
            return FanMode(current)?.isAutomatic == true
        }
    }
    #endif

    private func read(_ value: UnsafeMutablePointer<SMCVal_t>) -> kern_return_t {
        guard value.pointee.key.count == 4, value.pointee.key.utf8.count == 4 else { return kIOReturnBadArgument }
        self.keyInfoLock.lock()
        defer { self.keyInfoLock.unlock() }
        
        var result: kern_return_t = 0
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        
        input.key = FourCharCode(fromString: value.pointee.key)
        let keyInfo: SMCKeyData_t.keyInfo_t
        var cacheable = true
        if let cached = self.keyInfoCache[input.key] {
            keyInfo = cached
        } else {
            input.data8 = SMCKeys.readKeyInfo.rawValue
            result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
            if result != kIOReturnSuccess {
                return result
            }
            // SMC reports an unavailable key as 0x84 during sensor probing.
            if output.result == 0x84 {
                value.pointee.missingKey = true
                return kIOReturnNotFound
            }
            if output.result != 0 { return kIOReturnError }
            keyInfo = output.keyInfo
            cacheable = output.result == 0 && keyInfo.dataSize > 0 && keyInfo.dataSize <= value.pointee.bytes.count && keyInfo.dataType != 0
        }
        
        value.pointee.dataSize = UInt32(keyInfo.dataSize)
        value.pointee.dataType = keyInfo.dataType.toString()
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = SMCKeys.readBytes.rawValue
        
        result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
        if result == kIOReturnSuccess && output.result == 0 && cacheable {
            self.keyInfoCache[input.key] = keyInfo
        } else {
            self.keyInfoCache.removeValue(forKey: input.key)
        }
        if result != kIOReturnSuccess {
            return result
        }
        if output.result == 0x84 { return kIOReturnNotFound }
        if output.result != 0 { return kIOReturnError }
        
        memcpy(&value.pointee.bytes, &output.bytes, min(Int(value.pointee.dataSize), value.pointee.bytes.count))
        
        return kIOReturnSuccess
    }
    
    #if FAN_SERVICE
    private func write(_ value: SMCVal_t) -> kern_return_t {
        guard value.key.count == 4, value.key.utf8.count == 4 else { return kIOReturnBadArgument }
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        
        input.key = FourCharCode(fromString: value.key)
        input.data8 = SMCKeys.writeBytes.rawValue
        input.keyInfo.dataSize = IOByteCount32(value.dataSize)
        input.bytes = (value.bytes[0], value.bytes[1], value.bytes[2], value.bytes[3], value.bytes[4], value.bytes[5],
                       value.bytes[6], value.bytes[7], value.bytes[8], value.bytes[9], value.bytes[10], value.bytes[11],
                       value.bytes[12], value.bytes[13], value.bytes[14], value.bytes[15], value.bytes[16], value.bytes[17],
                       value.bytes[18], value.bytes[19], value.bytes[20], value.bytes[21], value.bytes[22], value.bytes[23],
                       value.bytes[24], value.bytes[25], value.bytes[26], value.bytes[27], value.bytes[28], value.bytes[29],
                       value.bytes[30], value.bytes[31])
                       
        let result = self.call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
        if result != kIOReturnSuccess {
            return result
        }
        
        // IOKit can return kIOReturnSuccess but SMC firmware may still reject the write.
        // Check SMC-level result code (0x00 = success, non-zero = error)
        if output.result != 0x00 {
            firmwareResult = output.result
            return kIOReturnError
        }
        
        return kIOReturnSuccess
    }
    
    #endif
    private func call(_ index: UInt8, input: inout SMCKeyData_t, output: inout SMCKeyData_t) -> kern_return_t {
        let inputSize = MemoryLayout<SMCKeyData_t>.stride
        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        
        return IOConnectCallStructMethod(self.conn, UInt32(index), &input, inputSize, &output, &outputSize)
    }
}
