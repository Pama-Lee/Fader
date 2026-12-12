import AppKit
import CoreAudio
import Foundation
import SwiftUI

/// Command-line diagnostics. Run through `open -n Fader.app --args ...` so the app (not the
/// terminal) is the process TCC checks. Only ever taps the pid it is given.
///
///   --list                                  print every app with a Core Audio process (no taps)
///   --selftest --pid N --out F              tap N, step the gain, write measurements to F (JSON)
///   --hold --pid N --gain G --out F         tap N at gain G until killed
///   --probe --pid N --seconds S --out F     measure what N contributes to the output mix
///   --snapshot F.png [--demo]               run the real Mixer for 2 s (or fixed demo rows)
///                                           and render the panel
enum SelfTest {
    static func handle(_ args: [String]) -> Bool {
        if args.contains("--list") { list(); return true }
        if let path = value("--snapshot", args) {
            MainActor.assumeIsolated { snapshot(to: URL(fileURLWithPath: path), demo: args.contains("--demo")) }
            return true
        }
        let out = value("--out", args).map { URL(fileURLWithPath: $0) }
        let pid = value("--pid", args).flatMap { pid_t($0) }
        if args.contains("--selftest"), let pid, let out { selftest(pid: pid, out: out); return true }
        if args.contains("--hold"), let pid, let out {
            hold(pid: pid, gain: value("--gain", args).flatMap(Float.init) ?? 0, out: out)
            return true
        }
        if args.contains("--probe"), let pid, let out {
            probe(pid: pid, seconds: value("--seconds", args).flatMap(Double.init) ?? 2, out: out)
            return true
        }
        return false
    }

    private static func value(_ flag: String, _ args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func wait(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private static func write(_ result: [String: Any], to url: URL) {
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func round(_ x: Double) -> Double { (x * 1e7).rounded() / 1e7 }

    private static func meters(_ m: Meters) -> [String: Any] {
        ["inRMS": round(m.inRMS), "outRMS": round(m.outRMS), "callbacks": m.callbacks, "inSamples": m.inSamples]
    }

    // MARK: modes

    @MainActor
    private static func demoMixer() -> Mixer {
        func row(_ bundleID: String, _ volume: Double, muted: Bool = false) -> Mixer.Row? {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return Mixer.Row(id: bundleID, name: name, icon: NSWorkspace.shared.icon(forFile: url.path),
                             volume: volume, muted: muted, problem: nil)
        }
        let speakers: String
        switch Bundle.main.preferredLocalizations.first ?? "en" {
        case "zh-Hans": speakers = "MacBook Pro 扬声器"
        case "zh-Hant": speakers = "MacBook Pro 揚聲器"
        case "ja": speakers = "MacBook Pro のスピーカー"
        default: speakers = "MacBook Pro Speakers"
        }
        return Mixer(demoRows: [
            row("com.apple.FaceTime", 0.55),
            row("com.apple.Music", 1),
            row("com.apple.Safari", 0.8, muted: true),
        ].compactMap { $0 }, outputName: speakers)
    }

    @MainActor
    private static func snapshot(to url: URL, demo: Bool) {
        _ = NSApplication.shared
        let mixer = demo ? demoMixer() : Mixer()
        if !demo { wait(2) }
        let view = NSHostingView(rootView: PanelView(mixer: mixer)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12)))
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        print(mixer.diagnostics)
        mixer.shutdown()
    }

    /// ▶ playing, ● recording; "→ gain" is what the running app would apply (saved settings).
    private static func list() {
        let apps = AppCatalog.snapshot(excluding: getpid())
        let saved = UserDefaults.standard.data(forKey: Mixer.settingsKey)
            .flatMap { try? JSONDecoder().decode([String: Mixer.Setting].self, from: $0) } ?? [:]
        let inCall = apps.values.contains(where: \.isInCall)
        print("call in progress: \(inCall)")
        for app in apps.values.sorted(by: { $0.key < $1.key }) {
            let pids = app.processObjects.compactMap { CA.pid(ofProcess: $0) }.map(String.init).joined(separator: ",")
            let gain = Mixer.plannedGain(for: app, setting: saved[app.key] ?? Mixer.Setting(), recent: false,
                                         callInProgress: inCall)
            print("\(app.isPlaying ? "▶" : " ")\(app.recordingObjects.isEmpty ? " " : "●") \(app.key)  \"\(app.name)\"  pids=\(pids)"
                  + (gain.map { "  → gain \($0)" } ?? ""))
        }
    }

    /// Asks TCC if needed; returns false if we still can't capture.
    private static func ensurePermission(_ result: inout [String: Any], _ out: URL) -> Bool {
        var status = AudioCapturePermission.status()
        result["permissionBefore"] = status.rawValue
        if status == .unknown {
            result["state"] = "waiting for permission prompt"
            write(result, to: out)
            var answered = false
            AudioCapturePermission.request { _ in answered = true }
            let deadline = Date().addingTimeInterval(180)
            while !answered && Date() < deadline { wait(0.2) }
            status = AudioCapturePermission.status()
        }
        result["permission"] = status.rawValue
        return status == .authorized
    }

    private static func outputUID() -> String? {
        CA.defaultOutputDevice().flatMap(CA.deviceUID)
    }

    /// Two unmuted, silent meter taps: `target` hears process N directly; `mix` is a global tap
    /// that excludes every other process that exists now (but includes Fader), i.e. N's share
    /// of what goes to the hardware, plus Fader's own output.
    private static func makeProbes(target: AudioObjectID, uid: String) throws -> (target: TapEngine, mix: TapEngine) {
        let ownObject = CA.processObject(forPID: getpid())
        let others = CA.processObjects().filter { $0 != target && $0 != ownObject }
        let targetTap = CATapDescription(stereoMixdownOfProcesses: [target])
        targetTap.muteBehavior = .unmuted
        let mixTap = CATapDescription(stereoGlobalTapButExcludeProcesses: others)
        mixTap.muteBehavior = .unmuted
        return (try TapEngine(description: targetTap, processes: [target], deviceUID: uid, gain: 0, name: "probe-target"),
                try TapEngine(description: mixTap, processes: [], deviceUID: uid, gain: 0, name: "probe-mix"))
    }

    private static func selftest(pid: pid_t, out: URL) {
        var result: [String: Any] = ["pid": Int(pid), "started": ISO8601DateFormatter().string(from: Date())]
        defer { write(result, to: out) }
        guard ensurePermission(&result, out) else { result["state"] = "no permission"; return }
        guard let target = CA.processObject(forPID: pid) else { result["state"] = "pid has no audio process"; return }
        guard let uid = outputUID() else { result["state"] = "no output device"; return }
        result["output"] = uid
        result["targetPlaying"] = CA.isRunningOutput(target)

        do {
            // Start the engine first so Fader has a process object the mix probe can include.
            let engine = try TapEngine(processes: [target], deviceUID: uid, gain: 1, name: "selftest")
            result["engineNotes"] = engine.notes
            wait(0.5)
            let probes = try makeProbes(target: target, uid: uid)

            var phases: [[String: Any]] = []
            func measure(_ label: String, gain: Float?) {
                if let gain { engine.gain = gain }
                wait(0.4)
                _ = engine.takeMeters(); _ = probes.target.takeMeters(); _ = probes.mix.takeMeters()
                wait(1.5)
                let e = engine.takeMeters(), t = probes.target.takeMeters(), m = probes.mix.takeMeters()
                var phase: [String: Any] = ["label": label, "engine": meters(e),
                                            "probeTarget": meters(t), "probeMix": meters(m)]
                if let gain { phase["gain"] = Double(gain) }
                if e.inRMS > 0 { phase["engineOutOverIn"] = round(e.outRMS / e.inRMS) }
                if t.inRMS > 0 { phase["mixOverTarget"] = round(m.inRMS / t.inRMS) }
                phases.append(phase)
                result["phases"] = phases
                write(result, to: out)
            }
            for gain: Float in [1, 0.5, 0.25, 0, 1] { measure("gain \(gain)", gain: gain) }

            engine.teardown()
            measure("after teardown", gain: nil)
            probes.target.teardown()
            probes.mix.teardown()
            result["state"] = "done"
        } catch {
            result["state"] = "error: \(error)"
        }
    }

    private static func hold(pid: pid_t, gain: Float, out: URL) {
        var result: [String: Any] = ["pid": Int(pid), "mode": "hold", "gain": Double(gain)]
        defer { write(result, to: out) }
        guard ensurePermission(&result, out) else { result["state"] = "no permission"; return }
        guard let target = CA.processObject(forPID: pid), let uid = outputUID() else {
            result["state"] = "no target or output"; return
        }
        do {
            let engine = try TapEngine(processes: [target], deviceUID: uid, gain: gain, name: "hold")
            result["state"] = "holding"
            result["faderPID"] = Int(getpid())
            while true {
                wait(1)
                result["engine"] = meters(engine.takeMeters())
                write(result, to: out)
            }
        } catch {
            result["state"] = "error: \(error)"
        }
    }

    private static func probe(pid: pid_t, seconds: Double, out: URL) {
        var result: [String: Any] = ["pid": Int(pid), "mode": "probe"]
        defer { write(result, to: out) }
        guard ensurePermission(&result, out) else { result["state"] = "no permission"; return }
        guard let target = CA.processObject(forPID: pid), let uid = outputUID() else {
            result["state"] = "no target or output"; return
        }
        do {
            let probes = try makeProbes(target: target, uid: uid)
            wait(0.4)
            _ = probes.target.takeMeters(); _ = probes.mix.takeMeters()
            wait(seconds)
            let t = probes.target.takeMeters(), m = probes.mix.takeMeters()
            result["probeTarget"] = meters(t)
            result["probeMix"] = meters(m)
            if t.inRMS > 0 { result["mixOverTarget"] = round(m.inRMS / t.inRMS) }
            result["state"] = "done"
        } catch {
            result["state"] = "error: \(error)"
        }
    }
}
