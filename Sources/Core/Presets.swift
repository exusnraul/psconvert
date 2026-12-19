import Foundation

enum Preset: String, CaseIterable, Identifiable, Codable {
    case instant, edit, youtube1440, youtube4K
    var id: String { rawValue }

    var title: String {
        switch self {
        case .instant: "Instant"
        case .edit: "Edit-ready"
        case .youtube1440: "YouTube 1440p"
        case .youtube4K: "YouTube 4K"
        }
    }

    var summary: String {
        switch self {
        case .instant: "Lossless repackage to MP4. Takes seconds, same size."
        case .edit: "Cropped to true 1080p, 10-bit, smooth scrubbing in Resolve."
        case .youtube1440: "Upscaled so YouTube streams it at a higher bitrate."
        case .youtube4K: "Upscaled to 4K for YouTube's best-quality stream."
        }
    }

    var symbol: String {
        switch self {
        case .instant: "bolt.fill"
        case .edit: "slider.horizontal.below.rectangle"
        case .youtube1440: "arrow.up.left.and.arrow.down.right"
        case .youtube4K: "sparkles.tv"
        }
    }

    var targetHeight: Int? {
        switch self {
        case .youtube1440: 1440
        case .youtube4K: 2160
        default: nil
        }
    }

    var fileSuffix: String {
        switch self {
        case .instant: ""
        case .edit: " (Edit)"
        case .youtube1440: " (1440p)"
        case .youtube4K: " (4K)"
        }
    }
}

enum EditCodec: String, CaseIterable, Identifiable, Codable {
    case hevc, proresLT
    var id: String { rawValue }
    var title: String { self == .hevc ? "HEVC 10-bit" : "ProRes 422 LT" }
}

enum AudioMode: String, CaseIterable, Identifiable, Codable {
    case original, pcm, aac
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: "Original (copy)"
        case .pcm: "Uncompressed 24-bit"
        case .aac: "AAC 320 kbps"
        }
    }
}

struct ConversionSettings: Codable, Equatable {
    var preset: Preset = .instant
    var editCodec: EditCodec = .hevc
    var audio: AudioMode = .pcm
    var loudness = false
    var deband = false
    var denoise = false
    /// 0 = off, up to 1 = strong (Contrast Adaptive Sharpening).
    var sharpen = 0.0

    var allowedAudio: [AudioMode] {
        switch preset {
        case .instant: [.original, .aac]
        case .edit: [.pcm, .aac]
        case .youtube1440, .youtube4K: [.aac]
        }
    }

    var effectiveAudio: AudioMode { allowedAudio.contains(audio) ? audio : allowedAudio[0] }
    var reencodesVideo: Bool { preset != .instant }
    var usesProRes: Bool { preset == .edit && editCodec == .proresLT }

    var shortDescription: String {
        var parts = [preset.title]
        if preset == .edit { parts.append(editCodec.title) }
        if reencodesVideo {
            if denoise { parts.append("denoise") }
            if deband { parts.append("deband") }
            if sharpen > 0 { parts.append("sharpen \(Int(sharpen * 100))%") }
        }
        parts.append(effectiveAudio.title)
        if loudness && effectiveAudio != .original { parts.append("-14 LUFS") }
        return parts.joined(separator: " · ")
    }
}

struct TrimRange: Codable, Equatable {
    var start: Double = 0
    var end: Double?
    var isActive: Bool { start > 0 || end != nil }
}

struct Estimate {
    let bytes: ClosedRange<Double>
    let seconds: Double
}

struct EncodePlan {
    let arguments: [String]
    let fileExtension: String
    let suffix: String
    let expectedVideoCodec: String
    let expectedWidth: Int
    let expectedHeight: Int
    let expectedDuration: Double
    let durationTolerance: Double
    let expectedAudioCodecs: [String]
    let estimate: Estimate
}

enum Planner {
    /// 1920×1080 at 59.94 fps — the PS5 capture the speed model was measured on (Apple M1).
    static let referencePixelRate = 1920.0 * 1080.0 * 59.94

    static func outputSize(_ info: MediaInfo, _ settings: ConversionSettings) -> (width: Int, height: Int) {
        let width = info.video.displayWidth, height = info.video.displayHeight
        guard let target = settings.preset.targetHeight, height > 0, height != target else { return (width, height) }
        var scaled = Int((Double(width) * Double(target) / Double(height)).rounded())
        scaled += scaled % 2
        return (scaled, target)
    }

    /// The FFmpeg video filter chain for re-encoding presets (also used for previews).
    static func videoFilters(_ info: MediaInfo, _ settings: ConversionSettings) -> [String] {
        guard settings.reencodesVideo else { return [] }
        var filters: [String] = []
        if settings.denoise { filters.append("hqdn3d=1.5:1.5:3:3") }
        if settings.deband {
            // Deband in 10-bit so the smoothed gradients don't re-band when stored.
            filters.append("format=yuv420p10le")
            filters.append("deband=1thr=0.012:2thr=0.012:3thr=0.012:range=16:blur=1")
        }
        let size = outputSize(info, settings)
        if size.height != info.video.displayHeight || size.width != info.video.displayWidth {
            filters.append("scale=\(size.width):\(size.height):flags=lanczos+accurate_rnd+full_chroma_int")
            filters.append("setsar=1")
        }
        if settings.sharpen > 0 { filters.append(String(format: "cas=%.2f", min(0.9, settings.sharpen))) }
        return filters
    }

    static func make(info: MediaInfo, settings: ConversionSettings, trim: TrimRange) throws -> EncodePlan {
        let start = max(0, trim.start)
        let end = min(trim.end ?? info.duration, info.duration)
        let length = end - start
        guard length >= 0.5 else { throw ConverterError.message("The trim range is empty. Check the start and end times.") }
        let trimmed = start > 0 || end < info.duration - 0.05
        let audioMode = settings.effectiveAudio

        if settings.preset == .instant, let issue = ConverterCore.instantIssue(info, copyAudio: audioMode == .original) {
            throw ConverterError.message("Instant mode can't keep this file lossless: \(issue) Pick Edit-ready instead.")
        }

        var args = ["-hide_banner", "-nostdin", "-loglevel", "error", "-stats_period", "0.5", "-progress", "pipe:1"]
        if start > 0 { args += ["-ss", seconds(start)] }
        args += ["-i", info.url.path]
        if trimmed { args += ["-t", seconds(length)] }
        args += ["-map", "0:v:0", "-map", "0:a?", "-map_metadata", "0"]

        let size = outputSize(info, settings)
        let videoCodec: String
        let fileExtension: String
        switch settings.preset {
        case .instant:
            videoCodec = info.video.codec
            fileExtension = "mp4"
            args += ["-c:v", "copy"]
            if info.video.codec == "hevc" { args += ["-tag:v", "hvc1"] }
            if trimmed { args += ["-avoid_negative_ts", "make_zero"] }
        case .edit, .youtube1440, .youtube4K:
            fileExtension = settings.preset == .edit ? "mov" : "mp4"
            let filters = videoFilters(info, settings)
            if !filters.isEmpty { args += ["-vf", filters.joined(separator: ",")] }
            // Keep every original frame and timestamp; never duplicate or drop frames.
            args += ["-fps_mode", "passthrough"]
            if settings.usesProRes {
                videoCodec = "prores"
                args += ["-c:v", "prores_ks", "-profile:v", "1", "-pix_fmt", "yuv422p10le", "-vendor", "apl0"]
            } else {
                videoCodec = "hevc"
                // Constant quality on Apple's media engine. Measured ~52 dB PSNR (visually lossless) at 80.
                let quality = settings.preset == .edit ? 80 : 75
                let gop = max(1, Int((info.video.frameRate > 0 ? info.video.frameRate : 60).rounded()))
                args += ["-c:v", "hevc_videotoolbox", "-q:v", "\(quality)", "-profile:v", "main10",
                         "-pix_fmt", "p010le", "-tag:v", "hvc1", "-g", "\(gop)"]
            }
            let video = info.video
            let sdrDefault = video.isHDR ? nil : "bt709"
            if let value = video.knownPrimaries ?? sdrDefault { args += ["-color_primaries", value] }
            if let value = video.knownTransfer ?? sdrDefault { args += ["-color_trc", value] }
            if let value = video.knownSpace ?? (video.isHDR ? nil : "bt709") { args += ["-colorspace", value] }
            args += ["-color_range", video.knownRange ?? "tv"]
        }

        var audioCodecs: [String]
        switch audioMode {
        case .original:
            args += ["-c:a", "copy"]
            audioCodecs = info.audio.map(\.codec)
        case .pcm:
            args += ["-c:a", "pcm_s24le"]
            audioCodecs = info.audio.map { _ in "pcm_s24le" }
        case .aac:
            args += ["-c:a", ConverterCore.aacEncoder]
            for (number, stream) in info.audio.enumerated() {
                args += ["-b:a:\(number)", stream.channels > 2 ? "512k" : "320k"]
            }
            audioCodecs = info.audio.map { _ in "aac" }
        }
        if settings.loudness && audioMode != .original && !info.audio.isEmpty {
            args += ["-af", "loudnorm=I=-14:TP=-1:LRA=11,aresample=\(info.audio.first?.sampleRate ?? 48000)"]
        }
        if fileExtension == "mp4" && settings.preset != .instant { args += ["-movflags", "+faststart"] }

        return EncodePlan(arguments: args,
                          fileExtension: fileExtension,
                          suffix: settings.preset.fileSuffix + (trimmed ? " (trim)" : ""),
                          expectedVideoCodec: videoCodec,
                          expectedWidth: size.width,
                          expectedHeight: size.height,
                          expectedDuration: length,
                          // Stream copy can only cut on keyframes, so trimmed copies may run a little long.
                          durationTolerance: settings.preset == .instant && trimmed ? 8 : 2,
                          expectedAudioCodecs: audioCodecs,
                          estimate: estimate(info: info, settings: settings, length: length))
    }

    /// Rough size and time, modeled on benchmarks of real PS5 footage on an Apple M1.
    static func estimate(info: MediaInfo, settings: ConversionSettings, length: Double) -> Estimate {
        let fps = info.video.frameRate > 0 ? info.video.frameRate : 60
        let size = outputSize(info, settings)
        let sourceUnits = Double(info.video.displayWidth * info.video.displayHeight) * fps / referencePixelRate
        let outputUnits = Double(size.width * size.height) * fps / referencePixelRate
        let fraction = info.duration > 0 ? length / info.duration : 1
        let audioMode = settings.effectiveAudio

        var audioBytes = 0.0
        for stream in info.audio {
            switch audioMode {
            case .original: audioBytes += Double(stream.bitRate > 0 ? stream.bitRate : 96_000) / 8 * length
            case .pcm: audioBytes += Double(max(stream.sampleRate, 48_000) * max(stream.channels, 2) * 3) * length
            case .aac: audioBytes += (stream.channels > 2 ? 512_000 : 320_000) / 8 * length
            }
        }

        if settings.preset == .instant {
            let bytes = Double(info.size) * fraction
            let seconds = bytes / 350_000_000 + (audioMode == .aac ? length / 150 : 0)
            return Estimate(bytes: bytes...bytes * 1.02, seconds: max(1, seconds))
        }

        // Seconds of work per second of footage: decode + encode + filters.
        var cost = 0.15 * sourceUnits
        var low: Double, high: Double
        let sourceVideoBitRate = Double(max(info.videoBitRate, 4_000_000))
        if settings.usesProRes {
            cost += 1.77 * outputUnits
            let rate = 200_000_000 * outputUnits
            low = rate * 0.4; high = rate * 1.05
        } else {
            cost += 0.26 * outputUnits
            switch settings.preset {
            case .youtube4K: low = sourceVideoBitRate * 1.2; high = sourceVideoBitRate * 3.0
            case .youtube1440: low = sourceVideoBitRate * 0.9; high = sourceVideoBitRate * 2.0
            default: low = sourceVideoBitRate * 0.8; high = sourceVideoBitRate * 1.9
            }
        }
        if outputUnits != sourceUnits { cost += 0.1 * outputUnits }
        if settings.denoise { cost += 0.2 * sourceUnits; high *= 0.97 }
        if settings.deband { cost += 0.35 * sourceUnits; high *= 1.2 }
        if settings.sharpen > 0 {
            cost += 0.2 * outputUnits
            if !settings.usesProRes { low *= 1.5; high *= 2.5 }
        }
        if settings.loudness { cost += 0.01 }
        let videoBytesLow = low / 8 * length, videoBytesHigh = high / 8 * length
        return Estimate(bytes: (videoBytesLow + audioBytes)...(videoBytesHigh + audioBytes),
                        seconds: max(1, cost * length))
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.3f", value) }
}
