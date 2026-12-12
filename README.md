# Fader

A macOS menu bar app for per-app speaker volume. Typical case: a WeChat video call is too loud
while the music is too quiet. Turn WeChat down to 30% and raise the system volume.

Requires macOS 14.2+. No audio driver: it uses Core Audio process taps.

## Build and install

```bash
scripts/build-app.sh            # → dist/Fader.app
scripts/build-app.sh --install  # → /Applications/Fader.app and start it
```

The first time you move a slider, macOS asks for "System Audio Recording" permission; click Allow.
If you clicked Deny by mistake: System Settings → Privacy & Security → Screen & System Audio
Recording → turn on Fader, then click "I've turned it on" in Fader's panel.

## How it works

- Only apps that are playing and not at 100% get tapped. At 100% Fader stays out of the audio
  path entirely.
- For each app: one process tap (`mutedWhenTapped`, which mutes the app's own output) plus a
  private aggregate device (tap + the current default output). The IOProc multiplies by the gain
  and writes to the output. Slider → gain is squared: 50% ≈ −12 dB.
- Helper processes are grouped into the app that launched them
  (`responsibility_get_pid_responsible_for_pid`), so Chrome/Edge helpers and WebKit.GPU are
  one row.
- Settings are saved per bundle ID (`defaults read dev.fader.app appSettings.v1`) and applied
  automatically the next time that app plays.
- On quit, kill or crash, the taps go away and every app is unmuted (private taps die with
  their process).

## Diagnostics

Run through `open -n dist/Fader.app --args …` so the permission check applies to Fader itself:

- `--list`: print the app grouping, no taps (can also run the binary directly).
- `--selftest --pid N --out f.json`: tap only process N, step the gain through
  1 / 0.5 / 0.25 / 0 / 1 and record input/output RMS.
- `--hold --pid N --gain G --out f.json`: hold a tap on N (for crash tests).
- `--snapshot f.png`: run the real Mixer for 2 s and render the panel to an image.

`log show --predicate 'process == "coreaudiod" AND eventMessage CONTAINS "Muter"'` shows when
each process was muted or unmuted.
