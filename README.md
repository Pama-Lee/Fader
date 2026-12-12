<p align="center">
  <img src="docs/icon.png" width="128" alt="Fader icon">
</p>

<h1 align="center">Fader</h1>

<p align="center">Set the volume of each Mac app separately, from the menu bar.</p>

<p align="center">
  <a href="https://github.com/Pama-Lee/Fader/releases/latest/download/Fader.dmg"><img src="docs/download-en.svg" height="48" alt="Download for macOS"></a>
  &nbsp;
  <a href="https://github.com/Pama-Lee/Fader/releases/latest/download/Fader.dmg"><img src="docs/download-zh.svg" height="48" alt="下载安装包"></a>
</p>

<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文（安装说明）</a></p>

The problem it solves: you're on a video call that is too loud while your music is too quiet.
Raising the system volume to hear the music makes the call even louder. With Fader, turn the
call down to 40%, turn the system volume up, and both sound right.

<p align="center"><img src="docs/panel-en.png" width="360" alt="Fader panel"></p>

- A slider and a mute button for every app that is playing sound
- Remembers each app's setting and applies it the next time that app plays
- Follows the default output device (plug in headphones and it keeps working)
- No audio driver or kernel extension: it uses Core Audio process taps (macOS 14.2+)
- Apps at 100% are left alone; Fader only sits in the audio path of apps you turned down
- Calls don't bury your music: during a FaceTime or WeChat call macOS turns every other app
  down by about 15 dB, and Fader keeps them at the level you chose instead
- A short guide on first launch, and it can open at login
- English, 简体中文, 繁體中文, 日本語

## Requirements

macOS 14.2 or later, on Apple silicon or Intel (the app is universal).

## Install

1. Click **Download for macOS** above to get `Fader.dmg`.
2. Open it and drag **Fader** onto **Applications**. (If you open Fader straight from the disk
   image instead, it offers to move itself there.)
3. Open Fader from Applications. A slider icon appears in the menu bar (there is no Dock icon).

The first time, a short guide shows where the icon is, asks for the audio permission and offers
to open Fader at login. You can change that later from the gear button in the panel, which
also shows the guide again.

<p align="center"><img src="docs/guide-en.png" width="420" alt="Fader welcome guide"></p>

The app is signed with a Developer ID and notarized by Apple, so it opens without warnings.

**Can't find the icon?** On a MacBook with a notch, a full menu bar hides icons behind the
notch. Open Fader again (from Applications or Spotlight) and the volume panel opens in a window.

**Updating.** Download the new `Fader.dmg` and replace the copy in Applications, or just open
the new copy and choose **Move to Applications**. An older Fader that is still running quits by
itself; only one copy runs at a time.

### Build from source

Needs Xcode 26 / the Swift 6.2 command line tools.

```bash
git clone https://github.com/Pama-Lee/Fader.git
cd Fader
scripts/build-app.sh --install   # builds, signs, copies to /Applications and starts it
```

`scripts/build-app.sh` without `--install` only builds `dist/Fader.app`. The app is built for
Apple silicon and Intel and joined with `lipo`.

The script signs with your "Apple Development" certificate if you have one, otherwise ad hoc.
With an ad hoc signature macOS may ask for the permission again after every rebuild.
`NOTARY_PROFILE=<profile> scripts/release.sh` builds the signed and notarized disk image.

### Permission

The guide asks for it; if you skipped that page, macOS asks the first time you turn an app
down. Fader needs to record system audio to read an app's sound and play it back at a lower
volume. Audio is processed on your Mac only; nothing is recorded or sent anywhere.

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

**Calls.** An app that uses voice processing (FaceTime, WeChat and most call apps) makes macOS
duck every other client of the output device to about 18% (−15 dB). Fader's playback would be
ducked too, so it registers itself as a ducker at an inaudible level (−0.0009 dB), which
exempts it. While some app is playing and recording at once, Fader also carries the other
playing apps, including those at 100%, so they keep their level for the length of the call.

Settings are stored per bundle ID: `defaults read dev.fader.app appSettings.v1`.

## Known limitations

- When an app *starts* playing, its first ~0.1 s plays at full volume before the tap kicks in.
- Switching the output device causes a brief glitch while the tap moves to the new device.
- Only the first two channels of a multichannel output device are used.
- The Intel half of the app has only been tested under Rosetta, not on an Intel Mac.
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
| `--guide dir` | Render every page of the welcome guide into `dir`, then click through an invisible guide window with stand-ins for the login item and the move, and write what happened to `dir/result.json` |
| `--install-into dir [--relaunch]` | Copy the app into `dir` the way "Move to Applications" does, and optionally open that copy |
| `--login-item [on\|off]` | Print, and optionally change, "Open at Login" |

`-onboardingVersion 0` as an extra argument shows the welcome guide on that launch.

To see when a process is muted or unmuted:

```bash
log show --last 5m --predicate 'process == "coreaudiod" AND eventMessage CONTAINS "Muter"'
```

## License

[MIT](LICENSE)
