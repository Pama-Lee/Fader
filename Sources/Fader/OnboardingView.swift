import AppKit
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(spacing: 0) {
            page
                .padding(.top, 14)      // the (transparent) title bar adds its own 32 pt above
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            footer
        }
        .frame(width: 520, height: 440)
    }

    // MARK: pages

    @ViewBuilder private var page: some View {
        switch model.step {
        case .move:
            Page(title: "Move Fader to Applications",
                 text: "Fader is running from a disk image or the Downloads folder. In Applications it keeps working after you eject the disk image, and it can open at login.") {
                HStack(spacing: 22) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
                    Image(systemName: "arrow.right").font(.system(size: 26, weight: .medium)).foregroundStyle(.tertiary)
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Installer.applications.path))
                        .resizable().frame(width: 96, height: 96)
                }
            } extra: {
                if let error = model.moveError {
                    Text("Couldn't move Fader: \(error) Drag Fader into the Applications folder yourself, then open it from there.")
                        .font(.callout).foregroundStyle(.red).note()
                }
            }
        case .welcome:
            Page(title: "Fader lives in the menu bar",
                 text: "Click the Fader icon at the top right of the screen to set the volume of each app that is playing sound. Fader has no Dock icon and no main window.") {
                MenuBarArt()
            } extra: {
                Text("Can't find the icon? The notch may be hiding it. Open Fader again and the volume panel appears.")
                    .font(.callout).foregroundStyle(.tertiary).note()
            }
        case .permission:
            Page(title: "Let Fader read app audio",
                 text: "To change an app's volume, Fader has to read that app's audio, so macOS will ask whether Fader may record system audio. The audio is processed on this Mac only and is never saved or sent anywhere.") {
                let granted = mixer.permission == .authorized
                ZStack {
                    Circle().fill((granted ? Color.green : Color.accentColor).opacity(0.14)).frame(width: 112, height: 112)
                    Image(systemName: granted ? "checkmark" : "waveform")
                        .font(.system(size: 46, weight: .medium))
                        .foregroundStyle(granted ? Color.green : Color.accentColor)
                }
            } extra: {
                switch mixer.permission {
                case .authorized:
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .denied:
                    Text("Permission was denied. Turn Fader on in System Settings and this page updates by itself.")
                        .font(.callout).foregroundStyle(.orange).note()
                case .unknown:
                    EmptyView()
                }
            }
        case .login:
            Page(title: "Keep Fader running",
                 text: "Your volume settings only apply while Fader is running.") {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
            } extra: {
                Toggle("Open Fader at login", isOn: $model.openAtLogin).toggleStyle(.switch)
            }
        }
    }

    // MARK: buttons

    private var footer: some View {
        HStack(spacing: 10) {
            if model.steps.count > 1 {
                HStack(spacing: 7) {
                    ForEach(model.steps.indices, id: \.self) { i in
                        Circle().fill(Color.primary.opacity(i == model.index ? 0.62 : 0.16)).frame(width: 6, height: 6)
                    }
                }
            }
            Spacer()
            if model.index > 0 {
                Button("Back") { model.back() }
            }
            buttons
        }
        .controlSize(.large)
        .padding(.horizontal, 26)
        .padding(.bottom, 22)
    }

    @ViewBuilder private var buttons: some View {
        switch model.step {
        case .move:
            Button("Not Now") { model.skipMove() }
            Button("Move to Applications") { model.moveToApplications() }.keyboardShortcut(.defaultAction)
        case .welcome:
            Button("Continue") { model.next() }.keyboardShortcut(.defaultAction)
        case .permission:
            switch mixer.permission {
            case .authorized:
                Button("Continue") { model.next() }.keyboardShortcut(.defaultAction)
            case .denied:
                Button("Later") { model.next() }
                Button("Open System Settings") { mixer.openPrivacySettings() }.keyboardShortcut(.defaultAction)
            case .unknown:
                Button("Later") { model.next() }
                Button("Allow…") { mixer.requestPermission() }.keyboardShortcut(.defaultAction)
            }
        case .login:
            Button("Done") { model.finish() }.keyboardShortcut(.defaultAction)
        }
    }
}

/// One page: picture, title, a paragraph, and whatever the page adds below it.
private struct Page<Art: View, Extra: View>: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @ViewBuilder var art: Art
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: 0) {
            art.frame(height: 136)
            Text(title).font(.title2.weight(.semibold)).multilineTextAlignment(.center).padding(.top, 20)
            Text(text).foregroundStyle(.secondary).note().padding(.top, 8)
            extra.padding(.top, 16)
        }
    }
}

private extension View {
    /// Centred, wrapping text at the pages' column width.
    func note() -> some View {
        multilineTextAlignment(.center)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 432)
    }
}

/// The right end of a menu bar with Fader's icon picked out, and a hint of the panel under it.
private struct MenuBarArt: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 15) {
                Spacer(minLength: 0)
                Image(systemName: "slider.vertical.3")
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 22)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6))
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Image(systemName: "switch.2")
                Text(verbatim: "9:41")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(width: 300, height: 32)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))

            VStack(spacing: 11) {
                sliderRow(0.4)
                sliderRow(0.85)
            }
            .padding(12)
            .frame(width: 164)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .padding(.leading, 46)
        }
    }

    private func sliderRow(_ value: CGFloat) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.22)).frame(width: 15, height: 15)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.13)).frame(width: 117, height: 4)
                Capsule().fill(Color.accentColor).frame(width: 117 * value, height: 4)
                Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .frame(width: 11, height: 11).offset(x: 117 * value - 5.5)
            }
        }
    }
}
