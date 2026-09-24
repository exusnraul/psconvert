# PS Convert

PS Convert is a small native Mac app for preparing PS5 gameplay recordings for DaVinci Resolve. It moves compatible video and audio streams from WebM into MP4 without re-encoding, so the streams retain their original quality. It runs locally through FFmpeg; files are not uploaded.

The current version was tested with a PS5 VP9 + Opus SDR recording on an M1 Mac. A 30-second output imported and exported successfully in DaVinci Resolve 21.1. The app also converted and checked the full 4.98 GB recording.

## What it does

- Choose or drop several videos, select a destination, and convert them one at a time.
- Inspect codecs before conversion and decline streams that would require re-encoding or might be lost.
- Show progress, elapsed time, output speed, and estimated remaining time.
- Allow cancellation and remove incomplete output.
- Check output streams, dimensions, duration, crop, and color metadata before showing a finished file.
- Keep source files untouched and add a number when an output name already exists.

The default mode accepts VP9, H.264, H.265, or AV1 video and Opus, AAC, MP3, AC-3, or E-AC-3 audio. Some combinations outside the tested PS5 format may still need a future compatibility mode. Remuxing does not make VP9 easier for Resolve to decode; use Resolve proxies if timeline playback needs help.

## Build and run

Requirements: macOS 13 or later, Apple Command Line Tools with Swift, and FFmpeg plus ffprobe installed through Homebrew. On Apple Silicon, `brew install ffmpeg` places them under `/opt/homebrew/bin`.

```sh
./build.sh
```

Open `dist/PS Convert.app` in Finder. The build script creates a locally signed app; it does not download dependencies. The app looks for FFmpeg and ffprobe under `/opt/homebrew/bin` or `/usr/local/bin`.

## Project layout

- `Sources/ConverterApp.swift` — SwiftUI interface and conversion queue.
- `Sources/ConverterCore.swift` — media inspection, FFmpeg execution, cancellation, and validation.
- `Tests/` — command-line conversion and cancellation smoke checks.
- `BRAND.md` — direction for the future app icon.
- `PLAN.md` — implementation notes and future modes.

The app bundle, build cache, source recordings, converted videos, and test media are ignored by Git. Build the app locally after cloning.
