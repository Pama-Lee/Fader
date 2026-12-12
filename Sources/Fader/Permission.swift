import Foundation

/// "System Audio Recording" (kTCCServiceAudioCapture). There is no public API to ask for it
/// up front, so this goes through TCC.framework the same way Apple's own sample apps do.
/// Without the grant a tap delivers silence while still muting the app, so Fader never
/// creates a tap before this says `.authorized`.
enum AudioCapturePermission {
    enum Status: String { case authorized, denied, unknown }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflightFn: PreflightFn? = handle.flatMap { dlsym($0, "TCCAccessPreflight") }
        .map { unsafeBitCast($0, to: PreflightFn.self) }
    private static let requestFn: RequestFn? = handle.flatMap { dlsym($0, "TCCAccessRequest") }
        .map { unsafeBitCast($0, to: RequestFn.self) }

    static func status() -> Status {
        guard let preflightFn else { return .unknown }
        switch preflightFn(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Shows the system prompt if the user hasn't decided yet. Completion runs on the main queue.
    static func request(_ completion: @escaping (Bool) -> Void) {
        guard let requestFn else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        requestFn(service, nil) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }
}
