import CoreAudio
import Foundation

/// Shared between the main thread and the real-time IO thread. Plain fields on purpose:
/// the IO thread must not lock or allocate, and a torn meter read only skews a diagnostic.
struct RenderState {
    var targetGain: Float
    var currentGain: Float
    /// Leading input buffers that belong to the output device's own inputs (a headset mic),
    /// not to the tap. They are switched off for our IOProc and skipped here.
    var skipInputBuffers: Int = 0
    var inSumSq: Double = 0
    var inSamples: Int = 0
    var outSumSq: Double = 0
    var outSamples: Int = 0
    var callbacks: Int = 0
}

struct Meters {
    var inRMS: Double
    var outRMS: Double
    var callbacks: Int
    var inSamples: Int
}

/// One process tap + one private aggregate device (tap + output device) + an IOProc that
/// copies the tapped audio to the output with a gain. The tap mutes the processes only while
/// our IOProc is reading it, and private taps / aggregates belong to this process, so the
/// HAL removes them (and the mute) when we stop or die.
final class TapEngine {
    let processObjects: [AudioObjectID]
    let deviceUID: String
    let tapUUID = UUID()

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let state: UnsafeMutablePointer<RenderState>
    private(set) var notes: [String] = []

    /// Tap the given processes, mute their own output while tapped, and play them back at `gain`.
    convenience init(processes: [AudioObjectID], deviceUID: String, gain: Float, name: String) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.muteBehavior = .mutedWhenTapped
        try self.init(description: description, processes: processes, deviceUID: deviceUID, gain: gain, name: name)
    }

    init(description: CATapDescription, processes: [AudioObjectID], deviceUID: String, gain: Float, name: String) throws {
        processObjects = processes
        self.deviceUID = deviceUID
        state = .allocate(capacity: 1)
        state.initialize(to: RenderState(targetGain: gain, currentGain: gain))

        description.uuid = tapUUID
        description.isPrivate = true
        description.name = name
        // Every stored property is set by now, so if anything below throws, deinit runs and
        // tears down whatever was created.
        try check(AudioHardwareCreateProcessTap(description, &tapID), String(localized: "Create process tap"))
        let format = try CA.read(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
        notes.append("tap: \(format.summary)")
        guard format.isFloat32 else { throw CAError(status: -1, what: String(localized: "Tap format isn't 32-bit float")) }
        try startAggregate(name: name)
    }

    deinit {
        teardown()
        state.deinitialize(count: 1)
        state.deallocate()
    }

    var gain: Float {
        get { state.pointee.targetGain }
        set { state.pointee.targetGain = max(0, min(newValue, 1)) }
    }

    func takeMeters() -> Meters {
        let s = state.pointee
        let m = Meters(inRMS: s.inSamples > 0 ? (s.inSumSq / Double(s.inSamples)).squareRoot() : 0,
                       outRMS: s.outSamples > 0 ? (s.outSumSq / Double(s.outSamples)).squareRoot() : 0,
                       callbacks: s.callbacks, inSamples: s.inSamples)
        state.pointee.inSumSq = 0
        state.pointee.inSamples = 0
        state.pointee.outSumSq = 0
        state.pointee.outSamples = 0
        state.pointee.callbacks = 0
        return m
    }

    func teardown() {
        stopAggregate()
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: aggregate device

    private func startAggregate(name: String) throws {
        guard let device = CA.device(forUID: deviceUID) else {
            throw CAError(status: -1, what: String(localized: "Output device not found: \(deviceUID)"))
        }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Fader · \(name)",
            kAudioAggregateDeviceUIDKey: "dev.fader.aggregate.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: tapUUID.uuidString,
            ]],
        ]
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), String(localized: "Create aggregate device"))

        let outStreams = CA.streams(aggregateID, scope: kAudioObjectPropertyScopeOutput)
        for stream in outStreams {
            guard let f = CA.virtualFormat(stream), f.isFloat32 else {
                throw CAError(status: -1, what: String(localized: "Output device format isn't 32-bit float"))
            }
        }
        guard !outStreams.isEmpty else { throw CAError(status: -1, what: String(localized: "Output device has no output streams")) }

        // An aggregate carries the sub-device's inputs too (a headset's mic). Those come first;
        // switch them off for our IOProc so we never open a microphone.
        let deviceInputStreams = CA.streams(device, scope: kAudioObjectPropertyScopeInput).count
        let aggregateInputStreams = CA.streams(aggregateID, scope: kAudioObjectPropertyScopeInput).count
        state.pointee.skipInputBuffers = deviceInputStreams
        notes.append("aggregate: \(aggregateInputStreams) input streams (\(deviceInputStreams) from the device), \(outStreams.count) output streams")

        let st = state
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inData, _, outData, _ in
            TapEngine.render(st, inData, outData)
        }, String(localized: "Create IOProc"))

        if deviceInputStreams > 0, let ioProcID {
            disableInputStreams(count: deviceInputStreams, ioProc: ioProcID)
        }
        try check(AudioDeviceStart(aggregateID, ioProcID), String(localized: "Start aggregate device"))
        exemptFromDucking()
    }

    private typealias DuckFn = @convention(c) (AudioObjectID, Float32, UnsafePointer<AudioTimeStamp>?, Float32) -> OSStatus
    private static let audioDeviceDuck: DuckFn? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AudioDeviceDuck").map { unsafeBitCast($0, to: DuckFn.self) }

    /// During a call, the calling app's voice processing ducks every other client of the output
    /// device by ~15 dB, and that includes us: an app played through Fader would suddenly drop
    /// 15 dB below where it was at 100%. coreaudiod exempts clients that are themselves ducking,
    /// so register as one at a level nobody can hear (−0.0009 dB). Level 1.0 would count as
    /// "not ducking" and not exempt us.
    private func exemptFromDucking() {
        guard let duck = Self.audioDeviceDuck else {
            notes.append("AudioDeviceDuck unavailable; playback may be ducked during calls")
            return
        }
        let status = duck(aggregateID, 0.9999, nil, 0)
        if status != noErr { notes.append("AudioDeviceDuck failed (\(fourCC(status)))") }
    }

    private func stopAggregate() {
        // No un-duck (level 1) here: coreaudiod keeps the ducking state per process, so it would
        // also drop the exemption of every other engine still running. It goes with the device.
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
    }

    private func disableInputStreams(count: Int, ioProc: AudioDeviceIOProcID) {
        // struct AudioHardwareIOProcStreamUsage { void *mIOProc; UInt32 mNumberStreams; UInt32 mStreamIsOn[]; }
        var address = propAddress(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(aggregateID, &address, 0, nil, &size) == noErr, size >= 16 else {
            notes.append("could not read IOProc stream usage; device inputs left on")
            return
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
        raw.storeBytes(of: unsafeBitCast(ioProc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, raw) == noErr else {
            notes.append("could not read IOProc stream usage; device inputs left on")
            return
        }
        let n = Int(raw.load(fromByteOffset: 8, as: UInt32.self))
        for i in 0..<min(n, count) {
            raw.storeBytes(of: UInt32(0), toByteOffset: 12 + 4 * i, as: UInt32.self)
        }
        let status = AudioObjectSetPropertyData(aggregateID, &address, 0, nil, size, raw)
        notes.append("disabled device input streams \(min(n, count))/\(n): \(status == noErr ? "ok" : fourCC(status))")
    }

    // MARK: real-time render (IO thread: no locks, no allocation)

    private static func render(_ st: UnsafeMutablePointer<RenderState>,
                               _ inData: UnsafePointer<AudioBufferList>,
                               _ outData: UnsafeMutablePointer<AudioBufferList>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        let outs = UnsafeMutableAudioBufferListPointer(outData)
        st.pointee.callbacks &+= 1

        // Up to two source channels (L, R) from the tap's buffers.
        var src0: UnsafeMutablePointer<Float>?
        var src1: UnsafeMutablePointer<Float>?
        var stride0 = 0, stride1 = 0, found = 0
        var inFrames = Int.max
        var i = st.pointee.skipInputBuffers
        while i < ins.count && found < 2 {
            let b = ins[i]
            i += 1
            let n = Int(b.mNumberChannels)
            guard n > 0, let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            inFrames = min(inFrames, Int(b.mDataByteSize) / (4 * n))
            var c = 0
            while c < n && found < 2 {
                if found == 0 { src0 = p + c; stride0 = n } else { src1 = p + c; stride1 = n }
                found += 1
                c += 1
            }
        }
        if found == 1 { src1 = src0; stride1 = stride0 }
        if found == 0 { inFrames = 0 }

        var totalOut = 0
        for b in outs { totalOut += Int(b.mNumberChannels) }

        let g0 = st.pointee.currentGain
        let g1 = st.pointee.targetGain
        var outSum: Double = 0
        var outCount = 0
        var channelBase = 0
        for b in outs {
            let n = Int(b.mNumberChannels)
            defer { channelBase += n }
            guard n > 0, let op = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frames = Int(b.mDataByteSize) / (4 * n)
            let usable = min(frames, inFrames)
            let step = usable > 0 ? (g1 - g0) / Float(usable) : 0
            for c in 0..<n {
                let ch = channelBase + c
                let o = op + c
                var f = 0
                if usable > 0, let l = src0, let r = src1, totalOut == 1 {
                    // Mono output: mix L and R.
                    while f < usable {
                        let v = 0.5 * (l[f * stride0] + r[f * stride1]) * (g0 + step * Float(f + 1))
                        o[f * n] = v
                        outSum += Double(v * v)
                        f += 1
                    }
                    outCount += usable
                } else if usable > 0, ch < 2, let s = (ch == 0 ? src0 : src1) {
                    let ss = ch == 0 ? stride0 : stride1
                    while f < usable {
                        let v = s[f * ss] * (g0 + step * Float(f + 1))
                        o[f * n] = v
                        outSum += Double(v * v)
                        f += 1
                    }
                    outCount += usable
                }
                while f < frames {
                    o[f * n] = 0
                    f += 1
                }
            }
        }
        st.pointee.currentGain = g1

        if let l = src0, let r = src1, inFrames > 0 {
            var inSum: Double = 0
            var f = 0
            while f < inFrames {
                let a = l[f * stride0], b = r[f * stride1]
                inSum += Double(a * a + b * b)
                f += 1
            }
            st.pointee.inSumSq += inSum
            st.pointee.inSamples += 2 * inFrames
        }
        st.pointee.outSumSq += outSum
        st.pointee.outSamples += outCount
    }
}

extension CA {
    static func device(forUID uid: String) -> AudioObjectID? {
        var address = propAddress(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), qualifier,
                                       &size, &device)
        }
        guard status == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }
}
