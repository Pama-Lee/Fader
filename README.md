# Fader

**English** · [简体中文](README.zh-CN.md)

A small menu bar app that sets the speaker volume of each Mac app separately.

The problem it solves: you're on a video call that is too loud while your music is too quiet.
Raising the system volume to hear the music makes the call even louder. With Fader, turn the
call down to 40%, turn the system volume up, and both sound right.

<p align="center"><img src="docs/panel-en.png" width="360" alt="Fader panel"></p>

- A slider and a mute button for every app that is playing sound
- Remembers each app's setting and applies it the next time that app plays
- Follows the default output device (plug in headphones and it keeps working)
- No audio driver or kernel extension: it uses Core Audio process taps (macOS 14.2+)
- Apps at 100% are never touched; Fader only sits in the audio path of apps you turned down
- English, 简体中文, 繁體中文, 日本語

## Requirements

macOS 14.2 or later.

## Install

**[Download Fader.dmg](https://github.com/Pama-Lee/Fader/releases/latest/download/Fader.dmg)**,
open it and drag Fader into Applications. The app is signed with a Developer ID and notarized
by Apple. Fader lives in the menu bar; it has no Dock icon.

### Build from source

Needs Xcode 26 / the Swift 6.2 command line tools.

```bash
git clone https://github.com/Pama-Lee/Fader.git
cd Fader
scripts/build-app.sh --install   # builds, signs, copies to /Applications and starts it
```

`scripts/build-app.sh` without `--install` only builds `dist/Fader.app`.

The script signs with your "Apple Development" certificate if you have one, otherwise ad hoc.
With an ad hoc signature macOS may ask for the permission again after every rebuild.
`NOTARY_PROFILE=<profile> scripts/release.sh` builds the signed and notarized disk image.

### Permission

The first time you turn an app down, macOS asks whether Fader may record system audio. Fader
needs this to read the app's sound and play it back at a lower volume. Audio is processed on
your Mac only; nothing is recorded or sent anywhere.

If you denied it: System Settings → Privacy & Security → Screen & System Audio Recording →
turn on Fader, then click "I've Turned It On" in Fader's panel.

## How it works

For every app you turn down, Fader:

1. creates a process tap on all of the app's audio processes (helpers such as browser renderers
   or WebKit GPU processes are grouped with the app that launched them), with
   `mutedWhenTapped`, so the app's own output is muted while Fader reads it;
2. creates a private aggregate device that combines the tap with the current default output;
3. copies the tapped audio to the output in the device's IO callback, multiplied by the gain.
   The slider is squared to get the gain, so 50% ≈ −12 dB.

The tap only exists while the app is playing (plus 8 seconds, so gaps between tracks don't
rebuild it). Private taps and aggregate devices belong to Fader's process: when Fader quits,
is killed or crashes, macOS removes them and every app plays at its normal volume again.

Settings are stored per bundle ID: `defaults read dev.fader.app appSettings.v1`.

## Known limitations

- When an app *starts* playing, its first ~0.1 s plays at full volume before the tap kicks in.
- Switching the output device causes a brief glitch while the tap moves to the new device.
- Only the first two channels of a multichannel output device are used.
- Not yet tested with output devices that also have inputs (AirPods, USB headsets). Fader
  switches off the device's input streams for its own IO callback, so it should not open the
  microphone.
- An aggregate or multi-output device as the default output is not supported.

## Diagnostics

Run these through `open -n dist/Fader.app --args …` so that the permission check applies to
Fader rather than your terminal:

| Flag | What it does |
| --- | --- |
| `--list` | Print every app with a Core Audio process and how processes are grouped (no taps; also works when running the binary directly) |
| `--selftest --pid N --out f.json` | Tap only process N, step the gain through 1 / 0.5 / 0.25 / 0 / 1 and write the input/output RMS |
| `--hold --pid N --gain G --out f.json` | Keep a tap on N at gain G until killed (crash tests) |
| `--snapshot f.png [--demo]` | Render the panel to an image (real apps, or fixed demo rows) |

To see when a process is muted or unmuted:

```bash
log show --last 5m --predicate 'process == "coreaudiod" AND eventMessage CONTAINS "Muter"'
```

## License

[MIT](LICENSE)
