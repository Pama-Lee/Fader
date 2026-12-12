import CoreAudio
import Foundation

struct CAError: Error, CustomStringConvertible {
    let status: OSStatus
    let what: String
    var description: String { String(localized: "\(what) failed (\(fourCC(status)))") }
}

func fourCC(_ status: OSStatus) -> String {
    let n = UInt32(bitPattern: status)
    let bytes = [UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)]
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }), let s = String(bytes: bytes, encoding: .ascii) {
        return "'\(s)'"
    }
    return String(status)
}

@inline(__always)
func check(_ status: OSStatus, _ what: @autoclosure () -> String) throws {
    if status != noErr { throw CAError(status: status, what: what()) }
}

func propAddress(_ selector: AudioObjectPropertySelector,
                 _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        initial: T) throws -> T {
        var address = propAddress(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value),
                  String(localized: "Read property \(fourCC(OSStatus(bitPattern: selector)))"))
        return value
    }

    static func readArray<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                             zero: T) throws -> [T] {
        var address = propAddress(selector, scope)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size),
                  String(localized: "Read property size \(fourCC(OSStatus(bitPattern: selector)))"))
        let count = Int(size) / MemoryLayout<T>.stride
        if count == 0 { return [] }
        var array = [T](repeating: zero, count: count)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &array),
                  String(localized: "Read property \(fourCC(OSStatus(bitPattern: selector)))"))
        return Array(array.prefix(Int(size) / MemoryLayout<T>.stride))
    }

    static func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = propAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    // MARK: devices

    static func defaultOutputDevice() -> AudioObjectID? {
        guard let id = try? read(system, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(0)),
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func deviceUID(_ device: AudioObjectID) -> String? {
        readString(device, kAudioDevicePropertyDeviceUID)
    }

    static func name(_ object: AudioObjectID) -> String? {
        readString(object, kAudioObjectPropertyName)
    }

    static func streams(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        (try? readArray(device, kAudioDevicePropertyStreams, scope: scope, zero: AudioObjectID(0))) ?? []
    }

    static func virtualFormat(_ stream: AudioObjectID) -> AudioStreamBasicDescription? {
        try? read(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
    }

    // MARK: processes

    static func processObjects() -> [AudioObjectID] {
        (try? readArray(system, kAudioHardwarePropertyProcessObjectList, zero: AudioObjectID(0))) ?? []
    }

    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var address = propAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<pid_t>.size), &qualifier,
                                                &size, &object)
        guard status == noErr, object != kAudioObjectUnknown else { return nil }
        return object
    }

    static func pid(ofProcess object: AudioObjectID) -> pid_t? {
        try? read(object, kAudioProcessPropertyPID, initial: pid_t(-1))
    }

    static func bundleID(ofProcess object: AudioObjectID) -> String? {
        guard let s = readString(object, kAudioProcessPropertyBundleID), !s.isEmpty else { return nil }
        return s
    }

    static func isRunningOutput(_ object: AudioObjectID) -> Bool {
        ((try? read(object, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0) != 0
    }

    static func isRunningInput(_ object: AudioObjectID) -> Bool {
        ((try? read(object, kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) ?? 0) != 0
    }
}

extension AudioStreamBasicDescription {
    var isFloat32: Bool {
        mFormatID == kAudioFormatLinearPCM
            && (mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && mBitsPerChannel == 32
    }

    var summary: String {
        let interleaved = (mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        return "\(Int(mSampleRate)) Hz, \(mChannelsPerFrame) ch, \(mBitsPerChannel)-bit"
            + (isFloat32 ? " float" : " fmt=\(fourCC(OSStatus(bitPattern: mFormatID)))")
            + (interleaved ? ", interleaved" : ", non-interleaved")
    }
}
