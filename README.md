# AudioRank

A tiny macOS menu bar app that keeps a ranked list of preferred **audio outputs** and **microphones**, and makes the highest-ranked connected device the default.

The itch: every time AirPods reconnect, macOS makes them the default *microphone* too. That drops them into the Bluetooth headset profile (16–24 kHz mono), and music sounds like a phone call. AudioRank puts the mic back on your desk mic and leaves the AirPods as output.

<img src="docs/screenshot.png" width="380" alt="AudioRank popover: current output and microphone with volume, input level meter and ranked device lists">

## What it does

- Keeps one ranked list for outputs and one for microphones. Devices are remembered by their CoreAudio UID, so a disconnected device keeps its place.
- When a device connects or disconnects, or macOS auto-switches right after one does, AudioRank sets the default to the highest-ranked available device.
- A switch you make yourself at any other time (in Sound settings, Control Center or an app) is left alone until the next connect or disconnect.
- **Never auto-select** marks a device that is never picked automatically, for example the AirPods mic. You can still choose it by hand.
- Newly seen devices go to the bottom of the list, so a new device never takes over.
- Popover UI:
  - The current output and microphone are shown as cards, with a volume or input-gain slider when the device has one.
  - A live input level meter runs while the popover is open. It stays off for Bluetooth mics, because opening one drops the headset to call quality.
  - AirPods and other Bluetooth headphones show left, right and case battery levels.
  - Drag rows to reorder, or click a row to use that device now. Right-click a row for Move, Never auto-select and Forget.
  - The menu bar icon follows the current output (AirPods, display, speakers).
- It reacts to CoreAudio property listeners instead of polling: 0% CPU when idle and about 25 MB of memory.

## Install

Requires macOS 13+ and the Xcode command line tools (`swiftc`).

```sh
git clone https://github.com/nc9/audiorank ~/Projects/AudioRank
cd ~/Projects/AudioRank
./build.sh
```

`build.sh` compiles `~/Applications/AudioRank.app` (ad-hoc signed) and installs a LaunchAgent (`com.nik.audiorank`), so it starts at login. The agent restarts the app after a crash but not after **Quit**. Use `./build.sh --no-load` to build without installing the agent.

Uninstall:

```sh
launchctl bootout gui/$(id -u)/com.nik.audiorank
rm ~/Library/LaunchAgents/com.nik.audiorank.plist
rm -rf ~/Applications/AudioRank.app
defaults delete com.nik.audiorank
```

## Notes

- Preferences live in `defaults read com.nik.audiorank`.
- Every automatic switch is logged to `~/Library/Logs/audiorank.log`.
- Setting the default output also sets the system (alert sound) output.
- Battery levels come from IOBluetooth's private `batteryPercent*` properties, which are what Control Center reads. They are refreshed when the popover opens and every 30 s while it stays open.
- The first time the popover opens, macOS asks for microphone access (for the meter) and Bluetooth access (for battery levels). With an ad-hoc signed build, macOS may ask again after each rebuild.
- On first run, mics are seeded with USB and built-in mics first and any AirPods mic set to never auto-select. Outputs start with the current default first.

## Similar apps

- [AudioPriorityBar](https://www.producthunt.com/products/audioprioritybar): free, MIT, the same idea with separate lists for headphones, speakers and mics.
- [SoundAnchor](https://mac.softpedia.com/get/Audio/SoundAnchor.shtml), [AudioWrangler](https://apps.apple.com/us/app/audiowrangler/id1565701763), [Audio Switchboard](https://apps.apple.com/app/id6761267361): paid, Mac App Store.
- [MicGuard](https://github.com/karakaya/MicGuard): locks one preferred input and output device.

## License

MIT
