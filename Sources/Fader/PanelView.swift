import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("应用音量").font(.headline)
                Spacer()
                Label(mixer.outputName, systemImage: "speaker.wave.2")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if mixer.permission == .denied {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Fader 没有「系统音频录制」权限，调了也不会生效。")
                        .font(.caption)
                    HStack {
                        Button("打开系统设置") { mixer.openPrivacySettings() }
                        Button("我已打开") { mixer.recheckPermission() }
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }

            if mixer.rows.isEmpty {
                Text("现在没有应用在出声")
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
                Text("调到 100% 就不经过 Fader")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 320)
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
                    Text(row.muted ? "静音" : "\(Int((row.volume * 100).rounded()))%")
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
                    .help(row.muted ? "取消静音" : "静音")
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
