import Foundation

enum ConverterError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let value) = self { return value }
        return nil
    }
}

struct StreamInfo {
    let index: Int
    let codec: String
    let type: String
    let width: Int
    let height: Int
    let pixelFormat: String?
    let colorSpace: String?
    let colorTransfer: String?
    let colorPrimaries: String?
    let colorRange: String?
    let cropTop: Int
    let cropBottom: Int
    let cropLeft: Int
    let cropRight: Int
    let frameRate: Double
    let bitRate: Int64
    let channels: Int
    let sampleRate: Int

    /// Size after the container's crop metadata is applied (PS5 codes 1920×1088 and crops 8 rows).
    var displayWidth: Int { max(0, width - cropLeft - cropRight) }
    var displayHeight: Int { max(0, height - cropTop - cropBottom) }
    /// Color tags with ffprobe's placeholder values removed.
    var knownPrimaries: String? { Self.known(colorPrimaries) }
    var knownTransfer: String? { Self.known(colorTransfer) }
    var knownSpace: String? { Self.known(colorSpace) }
    var knownRange: String? { Self.known(colorRange) }
    private static func known(_ value: String?) -> String? {
        guard let value, !["unknown", "unspecified", "reserved", ""].contains(value) else { return nil }
        return value
    }
    var isHDR: Bool { colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67" }
    var bitDepth: Int {
        guard let format = pixelFormat else { return 8 }
        if format.contains("p12") { return 12 }
        if format.contains("p10") || format.hasPrefix("p010") { return 10 }
        return 8
    }
}

struct MediaInfo {
    let url: URL
    let duration: Double
    let size: Int64
    let bitRate: Int64
    let video: StreamInfo
    let audio: [StreamInfo]
    let allStreams: [StreamInfo]

    /// Video bitrate, estimated from the container when the stream does not report one (WebM).
    var videoBitRate: Int64 {
        if video.bitRate > 0 { return video.bitRate }
        let total = bitRate > 0 ? bitRate : (duration > 0 ? Int64(Double(size) * 8 / duration) : 0)
        let audioTotal = audio.reduce(Int64(0)) { $0 + ($1.bitRate > 0 ? $1.bitRate : 96_000) }
        return max(0, total - audioTotal)
    }
}

enum ConverterCore {
    static func executable(_ name: String) throws -> URL {
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        for directory in paths {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        throw ConverterError.message("\(name) is missing. Install FFmpeg with Homebrew: brew install ffmpeg")
    }

    /// Runs a short-lived tool to completion and returns stdout, or throws with stderr.
    @discardableResult
    static func runTool(_ name: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = try executable(name)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Read stderr concurrently so a chatty tool cannot block on a full pipe.
        var errorData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errorData = errors.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        group.wait()
        if process.terminationStatus != 0 {
            let detail = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConverterError.message(detail.isEmpty ? "\(name) failed" : detail)
        }
        return data
    }

    private static let encoderList: String = {
        (try? runTool("ffmpeg", ["-hide_banner", "-encoders"])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }()

    static func hasEncoder(_ name: String) -> Bool {
        encoderList.contains(" \(name) ")
    }

    static var aacEncoder: String { hasEncoder("aac_at") ? "aac_at" : "aac" }

    static func inspect(_ url: URL) throws -> MediaInfo {
        let output: Data
        do {
            output = try runTool("ffprobe", ["-v", "error", "-show_format", "-show_streams", "-of", "json", url.path])
        } catch {
            throw ConverterError.message("Cannot inspect \(url.lastPathComponent): \(error.localizedDescription)")
        }
        guard let root = try JSONSerialization.jsonObject(with: output) as? [String: Any],
              let format = root["format"] as? [String: Any],
              let streamJSON = root["streams"] as? [[String: Any]] else {
            throw ConverterError.message("Cannot read media details from \(url.lastPathComponent).")
        }
        let streams = streamJSON.map { item -> StreamInfo in
            let crop = (item["side_data_list"] as? [[String: Any]])?.first { ($0["side_data_type"] as? String) == "Frame Cropping" }
            func cropValue(_ key: String) -> Int { crop?[key] as? Int ?? 0 }
            let rate = rational(item["avg_frame_rate"] as? String) ?? rational(item["r_frame_rate"] as? String) ?? 0
            return StreamInfo(index: item["index"] as? Int ?? 0,
                              codec: item["codec_name"] as? String ?? "unknown",
                              type: item["codec_type"] as? String ?? "unknown",
                              width: item["width"] as? Int ?? 0,
                              height: item["height"] as? Int ?? 0,
                              pixelFormat: item["pix_fmt"] as? String,
                              colorSpace: item["color_space"] as? String,
                              colorTransfer: item["color_transfer"] as? String,
                              colorPrimaries: item["color_primaries"] as? String,
                              colorRange: item["color_range"] as? String,
                              cropTop: cropValue("crop_top"),
                              cropBottom: cropValue("crop_bottom"),
                              cropLeft: cropValue("crop_left"),
                              cropRight: cropValue("crop_right"),
                              frameRate: rate,
                              bitRate: Int64(item["bit_rate"] as? String ?? "") ?? 0,
                              channels: item["channels"] as? Int ?? 0,
                              sampleRate: Int(item["sample_rate"] as? String ?? "") ?? 0)
        }
        guard let video = streams.first(where: { $0.type == "video" }) else {
            throw ConverterError.message("\(url.lastPathComponent) has no video stream.")
        }
        return MediaInfo(url: url,
                         duration: Double(format["duration"] as? String ?? "") ?? 0,
                         size: Int64(format["size"] as? String ?? "") ?? 0,
                         bitRate: Int64(format["bit_rate"] as? String ?? "") ?? 0,
                         video: video,
                         audio: streams.filter { $0.type == "audio" },
                         allStreams: streams)
    }

    private static func rational(_ text: String?) -> Double? {
        guard let parts = text?.split(separator: "/"), parts.count == 2,
              let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator > 0, numerator > 0 else { return nil }
        return numerator / denominator
    }

    /// Why Instant (stream copy) mode cannot keep this file lossless, or nil when it can.
    static func instantIssue(_ info: MediaInfo, copyAudio: Bool) -> String? {
        if info.allStreams.filter({ $0.type == "video" }).count != 1 {
            return "This file has several video streams; Instant would keep only one."
        }
        if !["vp9", "h264", "hevc", "av1"].contains(info.video.codec) {
            return "\(info.video.codec.uppercased()) video can't be copied into MP4 losslessly."
        }
        if copyAudio, let audio = info.audio.first(where: { !["opus", "aac", "mp3", "ac3", "eac3"].contains($0.codec) }) {
            return "\(audio.codec.uppercased()) audio can't be copied into MP4. Choose AAC audio."
        }
        if info.allStreams.contains(where: { $0.type != "video" && $0.type != "audio" }) {
            return "This file has an extra stream (subtitles or data) that MP4 might not keep."
        }
        return nil
    }

    static func destination(for source: URL, in folder: URL, suffix: String, fileExtension: String) -> URL {
        let base = source.deletingPathExtension().lastPathComponent + suffix
        var candidate = folder.appendingPathComponent(base).appendingPathExtension(fileExtension)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(number)").appendingPathExtension(fileExtension)
            number += 1
        }
        return candidate
    }

    static func checkFreeSpace(needed: Int64, folder: URL) throws {
        let values = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let free = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
        let required = needed + 256 * 1024 * 1024
        if free > 0 && free < required {
            throw ConverterError.message("Not enough free space in \(folder.lastPathComponent). Need about \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)), \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) available.")
        }
    }

    static func validate(plan: EncodePlan, source: MediaInfo, output: URL) throws {
        let result = try inspect(output)
        var problems: [String] = []
        if result.video.codec != plan.expectedVideoCodec {
            problems.append("video codec is \(result.video.codec), expected \(plan.expectedVideoCodec)")
        }
        if result.video.displayWidth != plan.expectedWidth || result.video.displayHeight != plan.expectedHeight {
            problems.append("picture is \(result.video.displayWidth)×\(result.video.displayHeight), expected \(plan.expectedWidth)×\(plan.expectedHeight)")
        }
        if result.audio.map(\.codec) != plan.expectedAudioCodecs {
            problems.append("audio is [\(result.audio.map(\.codec).joined(separator: ", "))], expected [\(plan.expectedAudioCodecs.joined(separator: ", "))]")
        }
        if abs(result.duration - plan.expectedDuration) > plan.durationTolerance {
            problems.append(String(format: "duration is %.1fs, expected %.1fs", result.duration, plan.expectedDuration))
        }
        if let primaries = source.video.knownPrimaries, result.video.colorPrimaries != primaries {
            problems.append("color primaries changed from \(primaries) to \(result.video.colorPrimaries ?? "none")")
        }
        if let transfer = source.video.knownTransfer, result.video.colorTransfer != transfer {
            problems.append("color transfer changed from \(transfer) to \(result.video.colorTransfer ?? "none")")
        }
        if result.size <= 0 { problems.append("file is empty") }
        if !problems.isEmpty {
            throw ConverterError.message("Output check failed: " + problems.joined(separator: "; ") + ".")
        }
    }
}
