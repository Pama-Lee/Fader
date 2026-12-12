import AppKit
import Combine
import SwiftUI

/// The volume panel in an ordinary window, for when the menu bar icon can't be reached (hidden
/// behind the notch, or a crowded menu bar). Opening Fader again while it runs shows this.
@MainActor
final class PanelWindowController: NSObject {
    let window: NSWindow
    private let host: NSHostingView<PanelView>
    private var changes: AnyCancellable?

    init(mixer: Mixer) {
        host = NSHostingView(rootView: PanelView(mixer: mixer))
        window = CloseableWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Fader"
        window.contentView = host
        window.isReleasedWhenClosed = false
        // Rows come and go; keep the window as tall as its content.
        changes = mixer.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.fit() }
        }
    }

    func show() {
        if !window.isVisible, let screen = NSScreen.main {
            // Top right, where the menu bar panel would have been.
            let area = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: area.maxX - window.frame.width - 14, y: area.maxY - 10))
        }
        fit()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Resizes to the content, keeping the title bar where it is.
    private func fit() {
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: host.fittingSize)).size
        guard size != window.frame.size else { return }
        let top = window.frame.maxY
        window.setFrame(NSRect(x: window.frame.minX, y: top - size.height, width: size.width, height: size.height),
                        display: true)
    }
}
