import AppKit

/// Two Faders would both tap the same apps, each muting the original and playing its own copy.
/// So only one runs: a newer copy replaces an older one that is still running, and anything
/// else defers to the copy that is already there and asks it to show its panel.
enum SingleInstance {
    static let showPanel = Notification.Name("dev.fader.app.show-panel")

    /// Returns false if this process should exit.
    static func claim() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
        guard !others.isEmpty else { return true }

        let mine = version(of: .main)
        let older = others.filter { other in
            guard let bundle = other.bundleURL.flatMap(Bundle.init(url:)) else { return false }
            return version(of: bundle).compare(mine, options: .numeric) == .orderedAscending
        }
        if let keeper = others.first(where: { !older.contains($0) }) {
            NSApplication.shared.yieldActivation(to: keeper)
            DistributedNotificationCenter.default().postNotificationName(showPanel, object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
            return false
        }

        // Quitting removes the old copy's taps; wait for that before creating ours.
        older.forEach { $0.terminate() }
        let running = { older.contains { !$0.isTerminated } }
        var deadline = Date().addingTimeInterval(5)
        while running(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        if running() {
            older.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
            deadline = Date().addingTimeInterval(2)
            while running(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        }
        return true
    }

    private static func version(of bundle: Bundle) -> String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
