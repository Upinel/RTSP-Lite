# Upinel RTSP Lite

A tiny native macOS viewer for RTSP cameras, built to sit on screen 24/7.

<img src="Resources/AppIcon.png" width="128" alt="Upinel RTSP Lite icon">

## Goal

**Extremely light, and it stays that way.** Low CPU, low RAM, and memory use that
does not creep up however long the app runs. Every feature is weighed against that;
anything that would make the app heavier or let it grow over time does not go in.

Measured on an Apple M5 Pro with one 1280×720, 30 fps H.264 camera:
about 2% of one CPU core and under 30 MB of memory.

## Features

- Several cameras in one window, arranged in an automatic grid
- `rtsp://` and `rtsps://` (including UniFi Protect's `?enableSrtp` addresses)
- H.264 and H.265, decoded by the Mac's hardware decoder
- Audio off by default, switchable per camera
- Camera name shown on each tile
- Automatic reconnect when a camera drops or goes silent
- Float on top, full screen, double-click a tile to zoom it
- No recording, no cache, nothing written to disk except a small settings file

## How it stays light

- **No web view, no player engine.** FFmpeg only reads the network stream; the
  compressed frames go straight to `AVSampleBufferVideoRenderer`, which decodes on
  the GPU and displays them.
- **No buffering.** Each frame is shown as soon as it is decoded and then dropped.
  There is no seek-back cache, so there is nothing to grow.
- **Audio is not even requested** from the camera unless you switch it on. When on,
  at most half a second of sound is ever queued.
- **Per-frame cleanup.** The read loop drains its autorelease pool on every frame,
  so system bookkeeping objects cannot pile up.

## Requirements

- macOS 14 or later
- Xcode command line tools (`xcode-select --install`)
- FFmpeg from Homebrew: `brew install ffmpeg pkg-config`

## Build

```sh
./build.sh
open "Upinel RTSP Lite.app"
```

The first launch asks for local network access; allow it so the app can reach your cameras.

The app links against Homebrew's FFmpeg libraries. If it stops launching after a
major FFmpeg upgrade, run `./build.sh` again.

## Use

| Action | How |
|---|---|
| Add a camera | ⌘N, then enter a name and the RTSP address |
| Edit, reconnect, remove, toggle audio | Right-click the tile |
| Zoom one camera | Double-click its tile (again to go back) |
| Reconnect all | ⌘R |
| Float on top | ⌘T |
| Full screen | ⌃⌘F |

Cameras are saved in `~/Library/Application Support/Upinel RTSP Lite/cameras.json`,
readable only by you because camera addresses usually contain an access token.

TLS certificates are not verified on `rtsps://` connections, because local recorders
use self-signed certificates. Use it on networks you trust.

## Checking memory

```sh
Tools/memcheck.sh 30
```

prints memory, live allocation count and CPU once a minute for 30 minutes while the
app runs. On a steady stream the allocation count must stay flat; if it climbs,
that is a bug.

## Project layout

| Path | What it is |
|---|---|
| `Sources/RTSPLite/RTSPStream.swift` | One camera connection: read loop, reconnect, timeouts |
| `Sources/RTSPLite/SampleBuilder.swift` | Converts the camera's H.264/H.265 data for the hardware decoder |
| `Sources/RTSPLite/AudioPlayer.swift` | Optional audio decode and playback |
| `Sources/RTSPLite/CameraView.swift` | Camera tile and grid layout |
| `Sources/RTSPLite/main.swift` | Window, menus, add/edit dialog |
| `Sources/RTSPLite/Store.swift` | Settings file |
| `Tools/make-icon.swift` | Regenerates the app icon |

## Licence

Copyright 2026 Upinel. Licensed under the [Apache License 2.0](LICENSE).

FFmpeg is a separate project under its own licence; this repository contains none of its code.
