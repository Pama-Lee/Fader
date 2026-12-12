import AppKit
import SwiftUI

struct FaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PanelView(mixer: delegate.mixer)
        } label: {
            Image(systemName: "slider.vertical.3")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var shared: AppDelegate?

    /// Created at launch, not when the panel opens, so saved volumes apply right away.
    let mixer = Mixer()
    private var signalSources: [DispatchSourceSignal] = []
    private var onboarding: OnboardingWindowController?
    private lazy var panelWindow = PanelWindowController(mixer: mixer)

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // On kill/logout remove our taps first. (A crash needs nothing: the HAL drops a dead
        // process's private taps and aggregates, and with them the mute.)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.mixer.shutdown()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }

        // Another copy was opened while this one runs (see SingleInstance).
        DistributedNotificationCenter.default().addObserver(forName: SingleInstance.showPanel, object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPanel() }
        }
        if Onboarding.isNeeded {
            showOnboarding()
        } else if Onboarding.shouldOfferMove {
            showOnboarding(steps: [.move])      // an update opened from its disk image
        }
    }

    /// Fader was opened again while running: the icon may be hidden, so show the panel in a window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    func showPanel() {
        if let onboarding {
            onboarding.show()
        } else {
            panelWindow.show()
        }
    }

    func showOnboarding(steps: [OnboardingModel.Step] = OnboardingModel.allSteps) {
        if onboarding == nil {
            let firstRun = Onboarding.isNeeded
            onboarding = OnboardingWindowController(mixer: mixer, steps: steps) { [weak self] completed in
                Onboarding.markDone()
                guard let self else { return }
                // This can run while the window is closing: let that finish before the window goes away.
                let finished = self.onboarding
                self.onboarding = nil
                DispatchQueue.main.async { _ = finished }
                // The first time, end on the thing the guide was about.
                if completed && firstRun { self.panelWindow.show() }
            }
        }
        onboarding?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        mixer.shutdown()
    }
}
