import AppKit
import CoreAudio
import Foundation

/// Keeps one TapEngine per app that is playing and has a non-default setting; apps at 100%
/// are left alone, so Fader stays out of the audio path until it's actually used. The one
/// exception is a call: see `plannedGain`.
@MainActor
final class Mixer: ObservableObject {
    struct Setting: Codable, Equatable {
        var volume: Double = 1
        var muted = false
        var isDefault: Bool { volume >= 0.999 && !muted }
        /// Slider position → linear gain. Squared so the lower half of the slider is usable.
        var gain: Float { muted ? 0 : Float(volume * volume) }
    }

    struct Row: Identifiable {
        let id: String
        let name: String
        let icon: NSImage
        let volume: Double
        let muted: Bool
        let problem: String?
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var outputName = ""
    @Published private(set) var permission = AudioCapturePermission.status()
    /// Some app is playing and recording at once (a call), so macOS is likely ducking the rest.
    @Published private(set) var callInProgress = false

    /// Keep a tap (and the row) this long after an app goes quiet, so gaps between
    /// tracks don't tear the tap down and rebuild it.
    static let quietGrace: TimeInterval = 8

    nonisolated static let settingsKey = "appSettings.v1"
    private var settings: [String: Setting]
    private var apps: [String: AudioApp] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var engines: [String: TapEngine] = [:]
    private var problems: [String: (signature: String, message: String)] = [:]
    private var graceTimers: [String: DispatchWorkItem] = [:]
    private var watched: [AudioObjectID: [(AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)]] = [:]
    private var knownPlaying: Set<AudioObjectID> = []
    private var knownRecording: Set<AudioObjectID> = []
    private var pollTimer: Timer?

    /// Play/pause is announced on kAudioProcessPropertyIsRunning (any IO); IsRunningOutput itself
    /// never notifies (measured on macOS 27). Watch both, and poll as a backstop for an app whose
    /// output or input starts while the other is already running (answering a call after the
    /// ringtone), which changes neither.
    private static let watchedSelectors = [kAudioProcessPropertyIsRunning, kAudioProcessPropertyIsRunningOutput]
    private static let pollInterval: TimeInterval = 3
    private var outputUID: String?
    private var requestingPermission = false
    private var lastPermissionCheck: Date?
    private var refreshScheduled = false
    /// Fixed content for screenshots and the guide's self-test: never asks the system anything.
    private var isDemo = false

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: Setting].self, from: data) {
            settings = saved
        } else {
            settings = [:]
        }
        _ = observe(CA.system, kAudioHardwarePropertyProcessObjectList)
        _ = observe(CA.system, kAudioHardwarePropertyDefaultOutputDevice)
        _ = observe(CA.system, kAudioHardwarePropertyServiceRestarted) { [weak self] in
            // coreaudiod restarted: every tap and aggregate is gone.
            self?.engines.removeAll()
            self?.watched.removeAll()
        }
        refresh()
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPlaying() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    /// Fixed rows for README screenshots (`--snapshot F.png --demo`): no listeners, no taps.
    init(demoRows: [Row], outputName: String, permission: AudioCapturePermission.Status = .authorized) {
        settings = [:]
        rows = demoRows
        self.outputName = outputName
        self.permission = permission
        isDemo = true
    }

    // MARK: user actions

    func setVolume(_ volume: Double, for key: String) {
        update(key) { $0.volume = max(0, min(volume, 1)) }
    }

    func toggleMute(_ key: String) {
        update(key) { $0.muted.toggle() }
    }

    func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
        NSWorkspace.shared.open(url)
    }

    func recheckPermission() {
        permission = AudioCapturePermission.status()
        problems.removeAll()
        reconcile()
    }

    /// Shows the system prompt if the user hasn't decided yet (the welcome guide's button).
    func requestPermission() {
        guard !isDemo else { return }
        lastPermissionCheck = nil
        askPermission()
    }

    /// Picks up a change made in System Settings; cheap enough to call every second.
    func refreshPermission() {
        guard !isDemo else { return }
        if AudioCapturePermission.status() != permission { recheckPermission() }
    }

    /// Unmute everything by removing our taps. Called on quit and on SIGTERM.
    func shutdown() {
        for engine in engines.values { engine.teardown() }
        engines.removeAll()
    }

    /// One line per live tap, for `--snapshot`.
    var diagnostics: String {
        let taps = engines.map { "\($0.key) gain=\($0.value.gain) processes=\($0.value.processObjects.count)" }
        return "permission=\(permission.rawValue) output=\(outputName) rows=\(rows.map(\.name)) taps=\(taps)"
    }

    // MARK: state

    private func update(_ key: String, _ change: (inout Setting) -> Void) {
        var setting = settings[key] ?? Setting()
        change(&setting)
        settings[key] = setting.isDefault ? nil : setting
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        engines[key]?.gain = setting.gain
        problems[key] = nil
        reconcile()
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        let now = Date()
        // Apps that were playing until this moment count as "recently played" from now.
        let wasPlaying = Set(apps.values.filter(\.isPlaying).map(\.key))
        apps = AppCatalog.snapshot(excluding: getpid())
        for key in wasPlaying { lastPlayed[key] = now }
        for app in apps.values where app.isPlaying { lastPlayed[app.key] = now }
        if wasPlaying.contains(where: { apps[$0]?.isPlaying != true }) {
            // Drop the row once the grace period is over.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietGrace + 0.2) { [weak self] in
                self?.publishRows()
            }
        }

        // Follow every process's play/pause.
        knownPlaying = Set(apps.values.flatMap(\.playingObjects))
        knownRecording = Set(apps.values.flatMap(\.recordingObjects))
        let current = Set(apps.values.flatMap(\.processObjects))
        for object in current where watched[object] == nil {
            watched[object] = Self.watchedSelectors.map { ($0, observe(object, $0)) }
        }
        for (object, blocks) in watched where !current.contains(object) {
            for (selector, block) in blocks {
                var address = propAddress(selector)
                AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
            }
            watched[object] = nil
        }

        if let device = CA.defaultOutputDevice() {
            outputUID = CA.deviceUID(device)
            outputName = CA.name(device) ?? ""
        } else {
            outputUID = nil
            outputName = String(localized: "No output device")
        }
        reconcile()
    }

    private func isRecent(_ key: String) -> Bool {
        guard let last = lastPlayed[key] else { return false }
        return Date().timeIntervalSince(last) < Self.quietGrace
    }

    /// The gain Fader should apply to an app right now, or nil to leave the app alone.
    ///
    /// During a call, the calling app's voice processing makes macOS duck every other app by
    /// ~15 dB, so music the user left at 100% suddenly plays at 18%. Fader's own playback is
    /// exempt from that ducking (see TapEngine.exemptFromDucking), so while a call is going on,
    /// every other playing app goes through Fader at its chosen level, 100% included.
    nonisolated static func plannedGain(for app: AudioApp, setting: Setting, recent: Bool,
                                        callInProgress: Bool) -> Float? {
        guard app.isPlaying || recent else { return nil }
        if !setting.isDefault { return setting.gain }
        if callInProgress && !app.isInCall { return setting.gain }
        return nil
    }

    private func plannedGain(_ key: String) -> Float? {
        guard let app = apps[key] else { return nil }
        return Self.plannedGain(for: app, setting: settings[key] ?? Setting(), recent: isRecent(key),
                                callInProgress: callInProgress)
    }

    private func reconcile() {
        for key in engines.keys where apps[key] == nil {
            destroyEngine(key)   // the app's processes are gone
        }
        callInProgress = apps.values.contains(where: \.isInCall)
        for (key, app) in apps {
            guard let gain = plannedGain(key) else {
                if engines[key] != nil { scheduleGraceCheck(key) }
                continue
            }
            if !app.isPlaying { scheduleGraceCheck(key) }
            ensureEngine(app, gain: gain)
        }
        publishRows()
    }

    private func ensureEngine(_ app: AudioApp, gain: Float) {
        let key = app.key
        guard let uid = outputUID else { return }
        if let engine = engines[key] {
            if engine.deviceUID == uid && Set(engine.processObjects) == Set(app.processObjects) {
                engine.gain = gain
                return
            }
            // Device or membership changed: build the new tap first, then drop the old one,
            // so the app never plays unattenuated in between.
        }
        guard permission == .authorized else {
            askPermission()
            return
        }
        let signature = "\(uid)|\(app.processObjects.sorted())"
        if let problem = problems[key], problem.signature == signature { return }
        do {
            let engine = try TapEngine(processes: app.processObjects, deviceUID: uid,
                                       gain: gain, name: app.name)
            engines[key]?.teardown()
            engines[key] = engine
            problems[key] = nil
        } catch {
            problems[key] = (signature, "\(error)")
            NSLog("Fader: \(app.name): \(error)")
            // An engine left on the old device would send this app's audio there; dropping it
            // lets the app play normally (unattenuated) on the new one.
            if let old = engines[key], old.deviceUID != uid { destroyEngine(key) }
        }
    }

    private func scheduleGraceCheck(_ key: String) {
        guard graceTimers[key] == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.graceTimers[key] = nil
            if self.plannedGain(key) == nil { self.destroyEngine(key) }
            self.publishRows()
        }
        graceTimers[key] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietGrace + 0.1, execute: item)
    }

    private func destroyEngine(_ key: String) {
        engines[key]?.teardown()
        engines[key] = nil
        graceTimers[key]?.cancel()
        graceTimers[key] = nil
    }

    private func askPermission() {
        // Denied: look again at most every few seconds (the user may flip it in System Settings).
        if permission == .denied, let last = lastPermissionCheck, Date().timeIntervalSince(last) < 5 { return }
        lastPermissionCheck = Date()
        permission = AudioCapturePermission.status()
        switch permission {
        case .authorized:
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        case .unknown where !requestingPermission:
            requestingPermission = true
            AudioCapturePermission.request { [weak self] granted in
                guard let self else { return }
                self.requestingPermission = false
                self.permission = granted ? .authorized : AudioCapturePermission.status()
                if self.permission == .unknown && !granted { self.permission = .denied }
                self.reconcile()
            }
        default:
            break
        }
    }

    private func publishRows() {
        rows = apps.values
            .filter { $0.isPlaying || isRecent($0.key) || engines[$0.key] != nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { app in
                let setting = settings[app.key] ?? Setting()
                var problem = problems[app.key]?.message
                if problem == nil, !setting.isDefault, permission == .denied {
                    problem = String(localized: "No permission to record system audio, volume not applied")
                }
                return Row(id: app.key, name: app.name, icon: app.icon,
                           volume: setting.volume, muted: setting.muted, problem: problem)
            }
    }

    private func pollPlaying() {
        for object in watched.keys
        where CA.isRunningOutput(object) != knownPlaying.contains(object)
            || CA.isRunningInput(object) != knownRecording.contains(object) {
            scheduleRefresh()
            return
        }
    }

    // MARK: listeners

    private func observe(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        before: (() -> Void)? = nil) -> AudioObjectPropertyListenerBlock {
        var address = propAddress(selector)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                before?()
                self?.scheduleRefresh()
            }
        }
        AudioObjectAddPropertyListenerBlock(object, &address, .main, block)
        return block
    }
}
