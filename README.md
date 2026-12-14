# iDigiPlayer

iDigiPlayer is a native macOS app for playing physical Audio CDs from external optical drives, alongside a digital library player for local music folders, SMB shares, and Navidrome servers.

It is written in Swift and SwiftUI using CoreAudio, AVAudioEngine, DiskArbitration, and DiscRecording.

## Screenshots

| Optical CD Deck | Digital Library & Navidrome |
| :---: | :---: |
| ![iDigiPlayer Optical CD Deck](docs/images/optical-cd-deck.jpg) | ![iDigiPlayer Digital Library](docs/images/digital-library.jpg) |

## Features

**Optical CD Deck**
- Detects mounted Red Book Audio CDs automatically and reads the Table of Contents directly without unnecessary drive seeks.
- Three optical engine modes in Settings:
  - **Standard:** Streams live from the disc using an 8-second anti-skip buffer.
  - **Hi-Fi:** Caches the CD into RAM in the background at moderate speed so playback stays silent and skip-free.
  - **Ultra Hi-Fi:** Caches the disc at maximum drive speed with automatic stall backoff.
- Optional one-time hardware authorization to unlock direct `/dev/rdiskX` speed control (`DKIOCCDSETSPEED`) using a bundled helper tool.
- Automatic MusicBrainz and Cover Art Archive lookup for track titles, album covers, and disc artwork (toggleable in Settings).

**Digital Library & Navidrome**
- Play lossless and compressed local audio folders or mounted SMB network shares.
- Connect to a Navidrome / OpenSubsonic server with bit-perfect raw streaming or transcoding, offline album downloads, playlists, and rating/play-count sync.
- Your existing Navidrome and local metadata and cover artwork are left untouched by default. MusicBrainz replacement and disc-scan downloads are opt-in in Settings.

**Audio & Interface**
- Automatic CoreAudio DAC sample-rate matching (with integer multiple/divisor fallback) when switching tracks or between CD and digital playback.
- Hardware-inspired aluminum deck layout with an expandable stereo waveform scrubber and master volume/balance wings on wider windows.
- Display-synchronized oscilloscope visualizer (`Command + T`) in a separate fullscreen window over pitch-black falling album and CD artwork, with album-matched trace colors and adjustable latency offset, gain, and time window (`View > Visualizer Settings...`).

## Privacy

- No analytics, telemetry, crash reporting, or tracking.
- Navidrome and SMB passwords are stored encrypted (AES-GCM) in `~/Library/Application Support/iDigiPlayer/` with user-only (`0600`) file permissions instead of the legacy macOS Keychain, so ad-hoc GitHub releases and Xcode builds never trigger Keychain password prompts on launch or updates.
- In CD mode, MusicBrainz and Cover Art Archive lookups are enabled by default using the disc's Table of Contents ID so physical CDs get track names and artwork automatically. You can turn this off in Settings.
- In Digital mode, external MusicBrainz lookups are off by default so your existing tags and cover art are never overwritten unless you enable them.

## Requirements

- macOS 14.0 (Sonoma) or later
- An external USB or Thunderbolt optical drive for Audio CD playback
- Xcode (to build the `.app` bundle, layered app icon, and bundled optical helper)

## Installing from GitHub Releases

Because prebuilt GitHub releases are not notarized with a paid Apple Developer ID certificate, macOS Gatekeeper will warn the first time you open a newly downloaded build (and again after replacing the app with an updated release). To allow a downloaded `.app`:

1. Open the downloaded `.dmg` from [Releases](https://github.com/Moltas-su/iDigiPlayer/releases) and drag `iDigiPlayer.app` into **Applications**.
2. Right-click (or Control-click) the app and choose **Open** (or allow it in **System Settings → Privacy & Security**), or run:

```bash
xattr -cr /Applications/iDigiPlayer.app
```

You only need to clear Gatekeeper once per installed/updated `.app` bundle—normal launches will not ask for your macOS password.

## Building from Source

1. Open `iDigiPlayer.xcodeproj` in Xcode.
2. Select the `iDigiPlayer` scheme and `My Mac` as the destination.
3. Build and run (`Command + R`).

If you change source files or build configuration via `scripts/generate_xcodeproj.py`, regenerate the project file with:

```bash
python3 scripts/generate_xcodeproj.py
```

To run the unit test suite from the terminal:

```bash
swift test
```

## License & Credits

Licensed under the MIT License. See `LICENSE` for details.

Audio CD TOC parsing, AIFF/PCM stream decoding, `cddafs` mount filtering, and disc spin simulation constants include patterns adapted from [CDPlayer](https://github.com/Kizarov3/CDPlayer) by Kizarov3 (MIT License).
