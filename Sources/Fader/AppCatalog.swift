import AppKit
import CoreAudio

/// One row in the panel: every Core Audio process that belongs to the same app.
struct AudioApp {
    let key: String              // bundle ID, or "exe:<name>" for bundle-less tools
    let name: String
    let icon: NSImage
    var processObjects: [AudioObjectID]
    /// The members whose output is running right now.
    var playingObjects: Set<AudioObjectID>
    /// The members whose input (microphone) is running right now.
    var recordingObjects: Set<AudioObjectID>
    var isPlaying: Bool { !playingObjects.isEmpty }
    /// Playing and recording at once: a call (or anything else using voice processing).
    var isInCall: Bool { isPlaying && !recordingObjects.isEmpty }
}

enum AppCatalog {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    /// libsystem's `responsibility_get_pid_responsible_for_pid`: maps a helper (Chrome Helper,
    /// WebKit.GPU, a call-audio XPC service) to the app that launched it.
    private static let responsibleFn: ResponsibleFn? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
            .map { unsafeBitCast($0, to: ResponsibleFn.self) }

    static func responsiblePID(_ pid: pid_t) -> pid_t {
        guard let responsibleFn else { return pid }
        let owner = responsibleFn(pid)
        return owner > 0 ? owner : pid
    }

    /// All apps that have a Core Audio process object, keyed by app.
    static func snapshot(excluding ownPID: pid_t) -> [String: AudioApp] {
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        }
        var apps: [String: AudioApp] = [:]
        for object in CA.processObjects() {
            guard let pid = CA.pid(ofProcess: object), pid > 0 else { continue }
            let owner = responsiblePID(pid)
            if pid == ownPID || owner == ownPID { continue }
            let (key, name, icon) = identify(pid: pid, owner: owner,
                                             audioBundleID: CA.bundleID(ofProcess: object),
                                             regularApps: regularApps)
            let playing: Set<AudioObjectID> = CA.isRunningOutput(object) ? [object] : []
            let recording: Set<AudioObjectID> = CA.isRunningInput(object) ? [object] : []
            if apps[key] == nil {
                apps[key] = AudioApp(key: key, name: name, icon: icon, processObjects: [object],
                                     playingObjects: playing, recordingObjects: recording)
            } else {
                apps[key]!.processObjects.append(object)
                apps[key]!.playingObjects.formUnion(playing)
                apps[key]!.recordingObjects.formUnion(recording)
            }
        }
        return apps
    }

    private static func identify(pid: pid_t, owner: pid_t, audioBundleID: String?,
                                 regularApps: [NSRunningApplication]) -> (String, String, NSImage) {
        // 1. The responsible app, then the process itself, if either is a real app.
        for candidate in [owner, pid] {
            if let app = NSRunningApplication(processIdentifier: candidate), let bid = app.bundleIdentifier {
                if app.activationPolicy != .regular, let parent = regularParent(of: bid, in: regularApps) {
                    return describe(parent)
                }
                return describe(app)
            }
        }
        // 2. A bundle ID that extends a running app's ID (com.tencent.xinWeChat.helper → WeChat).
        if let bid = audioBundleID {
            if let parent = regularParent(of: bid, in: regularApps) { return describe(parent) }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                let name = FileManager.default.displayName(atPath: url.path)
                    .replacingOccurrences(of: ".app", with: "")
                return (bid, clean(name), NSWorkspace.shared.icon(forFile: url.path))
            }
            return (bid, clean(bid.split(separator: ".").last.map(String.init) ?? bid), genericIcon)
        }
        // 3. A plain executable.
        let name = processName(pid) ?? "pid \(pid)"
        return ("exe:\(name)", name, genericIcon)
    }

    private static func regularParent(of bundleID: String, in apps: [NSRunningApplication]) -> NSRunningApplication? {
        apps.filter { bundleID.hasPrefix($0.bundleIdentifier! + ".") }
            .max { $0.bundleIdentifier!.count < $1.bundleIdentifier!.count }
    }

    private static func describe(_ app: NSRunningApplication) -> (String, String, NSImage) {
        let bid = app.bundleIdentifier!
        let name = app.localizedName ?? bid
        return (bid, clean(name), app.icon ?? genericIcon)
    }

    /// Some apps ship names with invisible direction marks (WhatsApp: U+200E).
    private static func clean(_ name: String) -> String {
        String(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint })
            .trimmingCharacters(in: .whitespaces)
    }

    private static let genericIcon = NSWorkspace.shared.icon(for: .unixExecutable)

    private static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
