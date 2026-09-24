# PS Convert — implementation and follow-up plan

## Objective

A lightweight native Mac app that prepares long PS5 recordings for DaVinci Resolve, prioritizing original quality and minimum waiting time.

## Findings on this Mac

- Apple M1 MacBook Air, 8 GB RAM.
- FFmpeg 8.1.1 and ffprobe already installed through Homebrew.
- Swift 6.3.3 command-line tools available.
- Installed DaVinci Resolve reports version 21.1.0.
- Desktop Cyberpunk sample: 4.98 GB, 38 minutes 23 seconds; VP9 video, Opus stereo audio at 48 kHz, SDR BT.709. Coded frame is 1920×1088 with 8 bottom rows cropped for 1920×1080 display, around 60 fps.
- A 30-second stream-copy MP4 was created successfully. The color tags and cropping metadata survived. See research/ps5-verification.json for packet and timestamp comparisons.
- The user imported the 30-second MP4 into Resolve 21.1 and exported from it successfully.
- The first app version is implemented in `Sources/`, with a built app in `dist/`.

## Proposed implementation

SwiftUI interface and Swift process management, using the existing FFmpeg/ffprobe executables for media processing. Python, Rust, or C++ wrappers would not materially accelerate stream-copy disk I/O. No web server or browser runtime required.

Default mode: Original quality MP4. Copy eligible video and audio streams without decoding or encoding. Preserve timing, color metadata, crop information, and all audio tracks. No scaling, frame-rate conversion, or HDR-to-SDR conversion. Explain unsupported input combinations instead of silently using a lossy mode.

Optional follow-up modes, after the original-quality path is validated:

- Compatibility mode: hardware H.264 or HEVC using VideoToolbox; clearly labeled as lossy. Benchmark on this machine before estimating throughput.
- Editing mode: ProRes MOV with PCM audio, for smoother timeline use where needed. This is a much larger, visually high-quality transcode, not mathematically lossless video. Do not assume base M1 has hardware ProRes encoding.

## First version

1. File selection and drag-and-drop, multiple-file queue, destination folder.
2. Quick codec inspection and eligibility result before conversion.
3. One active job by default to limit disk contention and memory use.
4. Progress, elapsed time, measured throughput, and estimated remaining time.
5. Cancellation, useful errors, output folder reveal, and conversion log.
6. Free-space preflight, no source deletion, no overwriting existing files, unique temporary output and final rename after success.
7. Prevent idle sleep during active conversion; release the assertion on success, failure, and cancellation.
8. Quick output validation of streams, duration, dimensions, color/crop metadata. Full packet verification belongs in the development checks or an optional verify action because it requires another complete read.

## Validation completed

- 30-second real PS5 sample imported and exported in Resolve, as confirmed by the user.
- Full 4.98 GB PS5 recording remuxed and passed the stream, dimension, crop, color, and duration output checks. The local run took about 6 seconds with the source apparently cached; this is not a general throughput promise.
- Cancellation test stopped the full-recording conversion and removed the temporary output.
- The app UI opened, selected a WebM and destination, converted it, and displayed the finished output.
- Existing-output collisions produce a numbered filename. Invalid codecs and extra streams receive clear errors before conversion.

## Follow-up work

- Check a full output in Resolve near the beginning, middle, and end if needed for user confidence beyond the 30-second sample.
- Test non-PS5 files with no audio or multiple audio streams as they become relevant.
- Add optional hardware H.264/HEVC or ProRes modes if the original-quality MP4 is insufficient for a particular workflow.
- Bundle FFmpeg only if the app needs to run on Macs without Homebrew. The current app uses the already installed FFmpeg on this Mac.

Conversion throughput will depend primarily on source/destination drives for stream copy. A 15 GB file takes about 150 seconds at an effective 100 MB/s or 30 seconds at 500 MB/s; these are illustrative arithmetic estimates, not measured promises. Reading and writing the same drive can lower throughput. Fast remuxing does not guarantee smooth VP9 timeline playback; use Resolve proxies if that becomes a separate bottleneck.

## References

- https://documents.blackmagicdesign.com/SupportNotes/DaVinci_Resolve_20_Supported_Codec_List.pdf
- https://ffmpeg.org/ffmpeg.html#Streamcopy
