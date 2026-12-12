import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("App Volume").font(.headline)
                Spacer()
                Label(mixer.outputName, systemImage: "speaker.wave.2")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if mixer.permission == .denied {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Fader doesn't have permission to record system audio, so volume changes won't apply.")
                        .font(.caption)
                    HStack {
                        Button("Open System Settings") { mixer.openPrivacySettings() }
                        Button("I've Turned It On") { mixer.recheckPermission() }
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }

            if mixer.rows.isEmpty {
                Text("No apps are playing sound")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                ForEach(mixer.rows) { row in
                    AppRowView(row: row, mixer: mixer)
                }
            }

            Divider()
            HStack {
                Text(mixer.callInProgress ? "In a call · other apps keep their volume" : "Apps at 100% bypass Fader")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                SettingsMenu()
                Button("Quit") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}

private struct SettingsMenu: View {
    @State private var openAtLogin = LoginItem.isEnabled

    var body: some View {
        Menu {
            Toggle("Open at Login", isOn: Binding(get: { openAtLogin }, set: { enabled in
                do {
                    try LoginItem.set(enabled)
                } catch {
                    NSLog("Fader: couldn't change the login item: \(error)")
                }
                openAtLogin = LoginItem.isEnabled
            }))
            Button("Show Welcome Guide…") { AppDelegate.shared?.showOnboarding() }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // The welcome guide or System Settings may have changed it since the panel was last open.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            openAtLogin = LoginItem.isEnabled
        }
    }
}

private struct AppRowView: View {
    let row: Mixer.Row
    let mixer: Mixer

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(nsImage: row.icon)
                .resizable()
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(row.name).lineLimit(1)
                    Spacer()
                    (row.muted ? Text("Muted") : Text(verbatim: "\(Int((row.volume * 100).rounded()))%"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Button {
                        mixer.toggleMute(row.id)
                    } label: {
                        Image(systemName: row.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 18)
                            .foregroundStyle(row.muted ? Color.red : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(row.muted ? Text("Unmute") : Text("Mute"))
                    Slider(value: Binding(get: { row.volume },
                                          set: { mixer.setVolume($0, for: row.id) }),
                           in: 0...1)
                        .controlSize(.small)
                        .disabled(row.muted)
                }
                if let problem = row.problem {
                    Text(problem)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
        }
    }
}
