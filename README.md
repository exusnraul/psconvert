# PS Convert

PS Convert is a native Mac app that prepares PS5 gameplay recordings for DaVinci Resolve and YouTube. It runs locally through FFmpeg; files are never uploaded and sources are never modified.

## Where quality goes (and where it doesn't)

- **Repackaging loses nothing.** Instant mode copies the PS5's video and audio into MP4 bit-for-bit (verified packet-identical).
- **The PS5 recording is the ceiling.** A 1080p60 capture is VP9 at roughly 9 Mbps, which shows blocking in fast motion and banding in dark scenes. No converter can restore detail that wasn't recorded. Recording at a higher resolution on the PS5 is the biggest single improvement.
- **The PS5 encodes 1920×1088** and asks players to crop 8 rows. Edit-ready and the YouTube modes apply that crop for real, so Resolve gets a true 1920×1080 frame and never rescales it.
- **YouTube gives 1440p and 4K uploads far more bitrate** than 1080p uploads. Upscaling doesn't invent detail, but the upload survives YouTube's compression much better.

## Modes

| Mode | What it makes | Speed on an M1* |
|---|---|---|
| **Instant** | Lossless MP4 (stream copy). Optional AAC audio. | Seconds |
| **Edit-ready** | Cropped 1080p, HEVC 10-bit (or ProRes 422 LT) + 24-bit PCM in MOV. Smooth scrubbing in Resolve. | ~2.5× realtime (ProRes ~0.5×) |
| **YouTube 1440p** | Lanczos upscale, HEVC 10-bit, AAC 320k MP4 | ~1.5× realtime |
| **YouTube 4K** | Lanczos upscale, HEVC 10-bit, AAC 320k MP4 | ~0.8× realtime |

*Measured with 1080p60 PS5 footage. Encodes use Apple's hardware HEVC encoder at constant quality (80 for editing, 75 for YouTube), which measured about 50–52 dB PSNR against the source: visually lossless. Every original frame and timestamp is kept (`-fps_mode passthrough`), and color tags (including HDR) are carried over.

Optional picture cleanup for the re-encoding modes:
- **Smooth banding:** `deband`, run in 10-bit.
- **Reduce noise and blocks:** light `hqdn3d`.
- **Sharpen:** `cas`, contrast-adaptive. Sharpening noticeably increases file size.

Audio can be copied, made uncompressed 24-bit, or made AAC 320 kbps. It can optionally be normalized to −14 LUFS.

## Features

- Drop files or whole folders onto the window or the Dock icon, or use "Open With".
- Mode cards with per-file estimates of output size and time, plus info badges: resolution, fps, codec, bitrate, HDR/SDR and audio.
- Before/after preview with a drag divider and an Actual Pixels zoom.
- Trim per video. Instant mode cuts on keyframes.
- Watch folder: point it at the PS5 USB export folder. New recordings (in nested folders too) are queued once they finish copying, and can convert automatically.
- Live progress with speed, time left and bytes written. A Dock badge, a notification when the queue finishes, cancellation, and sleep prevention while converting.
- Every output is inspected (codec, frame size, crop, audio, duration, color tags) before it appears under its final name. Existing files are never overwritten.

## Build and run

Requirements: macOS 13 or later, Apple Command Line Tools with Swift, and FFmpeg 7.1+ with ffprobe from Homebrew (`brew install ffmpeg`). The YouTube and Edit-ready modes need Apple silicon for hardware HEVC constant-quality encoding.

```sh
./build.sh
```

Open `dist/PS Convert.app`. The build script renders the app icon, writes the bundle and signs it locally.

Smoke-test every mode against a recording (runs encodes, output checks and cancellation):

```sh
Tests/run.sh path/to/recording.webm
```

## Project layout

- `Sources/Core/` — no UI. `Media.swift` (ffprobe inspection, validation), `Presets.swift` (modes, FFmpeg argument planning, size and time estimates), `Session.swift` (running FFmpeg, progress, cancellation, frame grabs).
- `Sources/App/` — SwiftUI app: `Model.swift` (queue, persistence, notifications), `ContentView.swift` (window, sidebar, mode cards), `JobCard.swift` (queue rows, trim), `PreviewSheet.swift` (before/after), `FolderWatcher.swift`.
- `Tools/MakeIcon.swift` — draws the app icon described in `BRAND.md`.
- `Tests/` — command-line smoke tests and `run.sh`.
- `PLAN.md` — findings, measurements and possible next steps.
