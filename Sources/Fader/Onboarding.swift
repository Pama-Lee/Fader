import AppKit
import SwiftUI

/// The welcome guide shown on first launch: where Fader lives, the audio permission, and
/// opening at login. Fader has no Dock icon and no window, so without it a first launch
/// looks like nothing happened.
enum Onboarding {
    private static let key = "onboardingVersion"
    private static let declinedMoveKey = "declinedMoveFrom"
    private static let current = 1

    static var isNeeded: Bool { UserDefaults.standard.integer(forKey: key) < current }
    static func markDone() { UserDefaults.standard.set(current, forKey: key) }

    /// A copy outside Applications offers to move itself: on first launch as the guide's first
    /// page, and later by itself (an update opened straight from its disk image). "Not Now" is
    /// remembered for that copy, so a Fader kept somewhere else on purpose asks only once.
    static var shouldOfferMove: Bool {
        Installer.shouldOfferMove && UserDefaults.standard.string(forKey: declinedMoveKey) != thisCopy
    }
    static func declineMove() { UserDefaults.standard.set(thisCopy, forKey: declinedMoveKey) }

    private static var thisCopy: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return version + " " + Bundle.main.bundlePath
    }
}

@MainActor
final class OnboardingModel: ObservableObject {
    enum Step: Equatable { case move, welcome, permission, login }

    /// Everything the guide does outside its own window, replaceable in the self-test.
    struct Actions {
        var setOpenAtLogin: (Bool) throws -> Void = { try LoginItem.set($0) }
        var install: () throws -> URL = { try Installer.install() }
        var relaunch: (URL) -> Void = { Installer.relaunch(at: $0) }
        var declineMove: () -> Void = { Onboarding.declineMove() }
    }

    /// Every page, with the "Move to Applications" page first when this copy is somewhere else.
    nonisolated static var allSteps: [Step] { (Installer.shouldOfferMove ? [.move] : []) + [.welcome, .permission, .login] }

    let mixer: Mixer
    let steps: [Step]
    @Published private(set) var step: Step
    @Published var openAtLogin: Bool
    @Published private(set) var moveError: String?

    private let actions: Actions
    private let onFinish: (_ completed: Bool) -> Void
    private var permissionTimer: Timer?

    /// - Parameters:
    ///   - steps: the pages to show, in order.
    ///   - openAtLogin: the switch on the last page; on by default the first time.
    init(mixer: Mixer, steps: [Step], openAtLogin: Bool, startAt: Step? = nil,
         actions: Actions = Actions(), onFinish: @escaping (_ completed: Bool) -> Void) {
        self.mixer = mixer
        self.steps = steps
        step = startAt ?? steps[0]
        self.openAtLogin = openAtLogin
        self.actions = actions
        self.onFinish = onFinish
    }

    var index: Int { steps.firstIndex(of: step) ?? 0 }
    var isLast: Bool { step == steps.last }

    func next() {
        guard !isLast else { return finish() }
        go(to: steps[index + 1])
    }

    func back() {
        if index > 0 { go(to: steps[index - 1]) }
    }

    /// "Not Now" on the move page.
    func skipMove() {
        actions.declineMove()
        next()
    }

    func moveToApplications() {
        do {
            let app = try actions.install()
            stopWatchingPermission()
            actions.relaunch(app)     // the new copy shows the guide again, without this page
        } catch {
            moveError = error.localizedDescription
        }
    }

    func finish() {
        if steps.contains(.login) {      // not when only the move page was shown
            do {
                try actions.setOpenAtLogin(openAtLogin)
            } catch {
                NSLog("Fader: couldn't change the login item: \(error)")
            }
        }
        stopWatchingPermission()
        onFinish(true)
    }

    /// The window was closed before the last page: the login item stays as it was.
    func cancel() {
        if step == .move { actions.declineMove() }
        stopWatchingPermission()
        onFinish(false)
    }

    private func go(to newStep: Step) {
        step = newStep
        stopWatchingPermission()
        guard newStep == .permission else { return }
        // The switch may be flipped in System Settings while this page is open.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.mixer.refreshPermission() }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func stopWatchingPermission() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private(set) var model: OnboardingModel!
    private var closing = false
    private let onClose: (_ completed: Bool) -> Void

    init(mixer: Mixer, steps: [OnboardingModel.Step] = OnboardingModel.allSteps,
         openAtLogin: Bool = LoginItem.isEnabled || Onboarding.isNeeded,
         actions: OnboardingModel.Actions = .init(), onClose: @escaping (_ completed: Bool) -> Void) {
        self.onClose = onClose
        window = CloseableWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        super.init()
        model = OnboardingModel(mixer: mixer, steps: steps, openAtLogin: openAtLogin,
                                actions: actions) { [weak self] completed in
            self?.close(completed: completed)
        }
        window.contentViewController = NSHostingController(rootView: OnboardingView(model: model, mixer: mixer))
        window.title = String(localized: "Welcome to Fader")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func show() {
        if !window.isVisible { place() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Centres the window. Not at init: it only takes its size from the SwiftUI content at its
    /// first layout, and centring an empty window puts its corner in the middle of the screen.
    func place() {
        if let content = window.contentViewController?.view { window.setContentSize(content.fittingSize) }
        window.center()
    }

    /// The close button (or ⌘W), as opposed to the guide closing its own window.
    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        closing = true
        model.cancel()
    }

    private func close(completed: Bool) {
        if !closing {
            closing = true
            window.close()
        }
        onClose(completed)
    }
}

/// Fader has no menu bar of its own, so ⌘W has to be handled by the window.
final class CloseableWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
