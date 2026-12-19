# PS Convert — findings and plan

## Version 2 (December 2026)

### Why converted videos looked worse

Investigation on the M1 MacBook Air (FFmpeg 8.1.1, macOS 26):

- Version 1 only stream-copied (`-c copy`), and outputs were packet-identical to the source. The converter was not losing quality.
- The PS5 1080p60 capture is VP9 at about 9.3 Mbps on average (4–20 Mbps by scene). That is the quality ceiling.
- The PS5 codes 1920×1088 with 8 rows of padding, cropped by metadata (`clap` in the MP4). If an editor ignores that crop, it scales 1088 → 1080 and softens the whole frame. Re-encoding modes now crop for real.
- Opus audio at about 90 kbps is the audio ceiling. It can only be preserved (copy or 24-bit PCM), not improved.

### Encoder measurements (busy 1080p60 PS5 footage, frame-aligned luma PSNR vs. source)

| Setting | Speed | Bitrate | PSNR |
|---|---|---|---|
| hevc_videotoolbox q70 (10-bit) | 2.55× | 18 Mbps | 49.2 dB |
| **hevc_videotoolbox q80 (10-bit)** — Edit-ready | 2.5× | 36 Mbps | 51.8 dB |
| hevc_videotoolbox q90 | 2.4× | 136 Mbps | 56.4 dB |
| h264_videotoolbox q80 | 2.6× | 21 Mbps | 48.5 dB |
| prores_ks 422 LT | 0.5× | 189 Mbps | 49.0 dB |
| **1440p lanczos + HEVC q75** | 1.4× | 36 Mbps | 50.8 dB |
| **4K lanczos + HEVC q75** | 0.84× | 55 Mbps | 52.0 dB |
| deband + cas 0.4 (1080p) | 1.0× | 99 Mbps | — (intentional change) |

Notes:
- VideoToolbox ignores `-b:v` as a target on this Mac (40M requested, 9 Mbps delivered). `-q:v` constant quality behaves well and adapts to content, so the app uses it.
- `prores_videotoolbox` fails on a base M1 (no ProRes engine), so ProRes uses `prores_ks`.
- FFmpeg's `psnr`/`ssim` filters mis-paired frames with these timestamps (a lossless encode scored 35 dB). Use frame-index alignment, e.g. decode both to raw and compare per frame.

### What version 2 added

Modes (Instant, Edit-ready, YouTube 1440p and 4K), cleanup filters, audio options and loudness normalization, trim, before/after preview, watch folder with auto-convert, per-file estimates and badges, notifications and Dock badge, app icon, Dock/"Open With" file opening, and validation of every output. See README.md.

## Possible next steps

- **Machine-learning upscaling.** macOS 26's VideoToolbox frame processor (`VTFrameProcessor` super-resolution) could replace lanczos for the YouTube modes. It needs a Swift decode → process → encode pipeline (AVFoundation can't decode VP9 directly; decode with FFmpeg and pipe raw frames) and benchmarking on the M1's 8 GB of RAM.
- **HDR → SDR tone mapping** for HDR captures headed to an SDR timeline. The Homebrew FFmpeg here lacks `zscale`/`libplacebo`, so this needs a different FFmpeg build or a Core Image path.
- **Two-pass loudness normalization** for exact −14 LUFS. Single-pass measured −13.1 LUFS on a 10-second clip.
- Bundle FFmpeg for Macs without Homebrew.
- Check a full-length Edit-ready file in Resolve near the beginning, middle and end.

## References

- https://documents.blackmagicdesign.com/SupportNotes/DaVinci_Resolve_20_Supported_Codec_List.pdf
- https://ffmpeg.org/ffmpeg.html#Streamcopy
- https://support.google.com/youtube/answer/1722171 (recommended upload bitrates)
