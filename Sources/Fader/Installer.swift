import AppKit

/// Moves a copy that runs from a disk image or Downloads into /Applications (welcome guide).
enum Installer {
    static let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)

    /// True when this copy is not in an Applications folder: it runs from a disk image, from
    /// Downloads, or from the read-only place macOS starts freshly downloaded apps in.
    static var shouldOfferMove: Bool {
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else { return false }
        return ![applications.path, NSHomeDirectory() + "/Applications"].contains { path.hasPrefix($0 + "/") }
    }

    /// Copies this app into `directory`. A copy that is already there goes to the Trash.
    static func install(into directory: URL = applications) throws -> URL {
        let files = FileManager.default
        let destination = directory.appendingPathComponent("Fader.app")
        let staging = directory.appendingPathComponent(".Fader-\(UUID().uuidString).app")
        try files.copyItem(at: Bundle.main.bundleURL, to: staging)
        do {
            if files.fileExists(atPath: destination.path) {
                try files.trashItem(at: destination, resultingItemURL: nil)
            }
            try files.moveItem(at: staging, to: destination)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
        clearQuarantine(destination)
        return destination
    }

    /// Opens `app` once this process has exited, then quits.
    static func relaunch(at app: URL) {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$0\"", app.path]
        try? waiter.run()
        NSApp.terminate(nil)
    }

    /// A copy made by an app keeps the download quarantine, so macOS would start it from a
    /// read-only location again and the guide would offer to move it forever. The user has
    /// already approved this app once; drop the flag from the new copy.
    private static func clearQuarantine(_ app: URL) {
        var paths = [app.path]
        if let contents = FileManager.default.enumerator(atPath: app.path) {
            for case let item as String in contents { paths.append(app.path + "/" + item) }
        }
        for path in paths { removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
    }
}
