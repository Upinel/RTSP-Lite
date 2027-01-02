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
- Disconnect cameras you are not watching; a disconnected camera uses no network, CPU or decoder
- Camera name shown on each tile, with the address in use (primary or backup) when backups are set
- Automatic reconnect when a camera drops or goes silent
- Backup addresses per camera: switches to a backup when the primary fails and returns to the primary when it is back
- UDP transport for plain `rtsp://` addresses, with automatic fallback to TCP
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

## Backup addresses

A camera can have one or more backup addresses (⌘N or right-click → Edit). The first
address is the primary.

- If the primary cannot connect or stops sending for 10 seconds, the next address is tried at once.
- While a backup is playing, the primary is checked after 10 seconds and then every
  30 seconds. A check is a brief second connection that closes as soon as it has
  received one packet, so only one stream is ever played at a time.
- When a check succeeds, playback returns to the primary. If the primary then drops
  again within a minute, checks are spaced further apart (up to 5 minutes) to avoid
  flipping back and forth.
- The tile label shows `primary` or `backup 1`, `backup 2`… so you can see which is on screen.

## UDP and TCP

Plain `rtsp://` addresses are tried over UDP first. If no video arrives within 6
seconds the camera is reconnected over TCP, and it stays on TCP until the app is
restarted or the camera is reconnected by hand. Tick "TCP only" in the camera's
settings to skip UDP, for example if the picture breaks up on a lossy network.

`rtsps://` addresses always use TCP; that is how FFmpeg carries encrypted RTSP.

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
| Disconnect a camera | Right-click the tile → Disconnect, or untick it in the Cameras menu (⌘1–⌘9) |
| Connect it again | Tick it in the Cameras menu (⌘1–⌘9) |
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
