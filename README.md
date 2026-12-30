<p align="center"><img src="Icon/icon.png" width="128" alt="Approwler icon"></p>

# Approwler

A macOS menu bar app that sends the audio of **a single app** to a Sonos speaker. Everything else keeps playing on your Mac.

It was built to play Apple Music, with AutoMix, on a Sonos Play:1, which doesn't support AirPlay 2.

<p align="center"><img src="docs/screenshot.png" width="700" alt="Approwler open from the menu bar, playing a song on a Sonos speaker"></p>

## Features

- Captures only the app you choose and mutes it on the Mac while it plays on the speaker.
- Keeps AutoMix, because the mix happens on the Mac before the audio is sent.
- Shows the current song from Music or Spotify, with artwork, controls, and a progress bar.
- Controls the speaker volume.
- Reconnects on its own after a network drop, a speaker restart, or the Mac waking from sleep.
- Lives only in the menu bar, with no window or Dock icon.
- Available in English and Spanish.

## Requirements

- A Mac with Apple Silicon running macOS 14.4 or later.
- A Sonos speaker on the same network.

It also detects other UPnP/DLNA speakers that accept WAV, but it has only been tested with a Sonos Play:1.

## Installation

### Download

1. Get the latest version from the [Releases page](https://github.com/cbc-cervantes/approwler/releases/latest) and unzip it.
2. Move `Approwler.app` to your Applications folder and open it.
3. macOS will block it the first time, because the app is not notarized by Apple. Go to **System Settings > Privacy & Security** and choose **Open Anyway**.
4. Accept the [permissions](#permissions) and look for the claws in the menu bar.

### Build from source

This requires Xcode or its command line tools.

```sh
./build.sh
rm -rf /Applications/Approwler.app
mv Approwler.app /Applications/
open /Applications/Approwler.app
```

When updating, first choose **Quit Approwler** in the menu.

## Usage

1. In Music, keep **your Mac** as the AirPlay output.
2. Click the claws in the menu bar and choose the app.
3. Turn on the switch for your speaker.

The claws are dimmed when disconnected and solid while playing. To stop the app, choose **Quit Approwler**.

The interface starts in your Mac's language. Use the **ES / EN** switch in the bottom corner of the menu to change it.

### Permissions

| Permission | Used for |
|---|---|
| System audio recording | Capturing the chosen app |
| Local network | Finding the speaker and sending it audio |
| Automation | Showing and controlling the song in Music or Spotify |

## Limitations

- There is a delay of a couple of seconds, so it isn't suitable for video.
- It plays to one speaker or Sonos group at a time.
- WAV files have a maximum size: after about 6 hours of continuous playback there is a short pause while it reconnects.

## How it works

```
App → capture (Core Audio) → WAV over HTTP → speaker (UPnP)
```

| File | Contents |
|---|---|
| `Sources/AppCapture.swift` | Captures the audio of one app |
| `Sources/StreamServer.swift` | HTTP server that delivers the WAV |
| `Sources/Speakers.swift` | Speaker discovery and control |
| `Sources/Model.swift` | App state, session, and reconnection |
| `Sources/NowPlaying.swift` | Current song and controls |
| `Sources/ApprowlerApp.swift` | Menu bar interface |
| `Sources/MenuIcon.swift` | Menu bar icon |
| `Sources/Localized.swift` | Spanish and English text |
| `Icon/make-icon.swift` | Draws the app icon: `swift Icon/make-icon.swift` |

The audio is served at a random address, unencrypted, and only while a speaker is connected.

## Troubleshooting

- **The speaker doesn't appear:** check that the Mac is on the same network and that Approwler has the **Local Network** permission in System Settings.
- **The speaker doesn't start playing:** allow Approwler in the macOS firewall.
- **AutoMix doesn't work:** make sure the output in Music is the Mac and not an AirPlay speaker.
- **Anything else:** the log is at `~/Library/Logs/Approwler.log`.
