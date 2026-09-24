import Foundation
import IOKit.pwr_mgt

struct MediaInfo {
    let duration: Double
    let size: Int64
    let video: StreamInfo
    let audio: [StreamInfo]
    let allStreams: [StreamInfo]
}

struct StreamInfo {
    let codec: String
    let type: String
    let width: Int
    let height: Int
    let colorSpace: String?
    let colorTransfer: String?
    let colorPrimaries: String?
    let cropBottom: Int
}

enum ConverterError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let value) = self { return value }
        return nil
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

    static func inspect(_ url: URL) throws -> MediaInfo {
        let probe = try executable("ffprobe")
        let process = Process()
        process.executableURL = probe
        process.arguments = ["-v", "error", "-show_format", "-show_streams", "-of", "json", url.path]
        let pipe = Pipe()
        let errors = Pipe()
        process.standardOutput = pipe
        process.standardError = errors
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let detail = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ConverterError.message("Cannot inspect \(url.lastPathComponent): \(detail.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard let root = try JSONSerialization.jsonObject(with: output) as? [String: Any],
              let format = root["format"] as? [String: Any],
              let streamJSON = root["streams"] as? [[String: Any]] else {
            throw ConverterError.message("Cannot read media details from \(url.lastPathComponent).")
        }
        let streams = streamJSON.map { item -> StreamInfo in
            let crop = (item["side_data_list"] as? [[String: Any]])?.first { ($0["side_data_type"] as? String) == "Frame Cropping" }
            return StreamInfo(codec: item["codec_name"] as? String ?? "unknown",
                              type: item["codec_type"] as? String ?? "unknown",
                              width: item["width"] as? Int ?? 0,
                              height: item["height"] as? Int ?? 0,
                              colorSpace: item["color_space"] as? String,
                              colorTransfer: item["color_transfer"] as? String,
                              colorPrimaries: item["color_primaries"] as? String,
                              cropBottom: crop?["crop_bottom"] as? Int ?? 0)
        }
        guard let video = streams.first(where: { $0.type == "video" }) else {
            throw ConverterError.message("\(url.lastPathComponent) has no video stream.")
        }
        return MediaInfo(duration: Double(format["duration"] as? String ?? "") ?? 0,
                         size: Int64(format["size"] as? String ?? "") ?? 0,
                         video: video,
                         audio: streams.filter { $0.type == "audio" },
                         allStreams: streams)
    }

    static func checkEligibility(_ info: MediaInfo) throws {
        guard info.allStreams.filter({ $0.type == "video" }).count == 1 else {
            throw ConverterError.message("This file has multiple video streams. Copying only one would discard footage.")
        }
        guard ["vp9", "h264", "hevc", "av1"].contains(info.video.codec) else {
            throw ConverterError.message("Video codec \(info.video.codec) cannot be copied to a Resolve-ready MP4. This app does not silently re-encode video.")
        }
        for audio in info.audio where !["opus", "aac", "mp3", "ac3", "eac3"].contains(audio.codec) {
            throw ConverterError.message("Audio codec \(audio.codec) cannot be copied to this MP4. The original file is unchanged.")
        }
        if info.allStreams.contains(where: { $0.type != "video" && $0.type != "audio" }) {
            throw ConverterError.message("This file has an extra stream that MP4 might not preserve. The original file is unchanged.")
        }
    }

    static func destination(for source: URL, in folder: URL) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent(base).appendingPathExtension("mp4")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(number)").appendingPathExtension("mp4")
            number += 1
        }
        return candidate
    }

    static func checkFreeSpace(source: MediaInfo, folder: URL) throws {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
        let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let needed = source.size + max(256 * 1024 * 1024, source.size / 20)
        if free < needed {
            throw ConverterError.message("Not enough free space in \(folder.lastPathComponent). Need about \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) available.")
        }
    }

    static func validate(source: MediaInfo, output: URL) throws {
        let result = try inspect(output)
        guard result.video.codec == source.video.codec,
              result.video.width == source.video.width,
              result.video.height == source.video.height,
              result.video.cropBottom == source.video.cropBottom,
              result.video.colorSpace == source.video.colorSpace,
              result.video.colorTransfer == source.video.colorTransfer,
              result.video.colorPrimaries == source.video.colorPrimaries,
              result.audio.map(\.codec) == source.audio.map(\.codec),
              abs(result.duration - source.duration) < 2.0,
              result.size > 0 else {
            throw ConverterError.message("Output inspection found a stream, duration, or color mismatch.")
        }
    }
}

final class RemuxSession: @unchecked Sendable {
    private(set) var process: Process?
    private(set) var tempURL: URL?
    private var cancelled = false
    private var sleepAssertion: IOPMAssertionID = 0
    private let lock = NSLock()

    func cancel() {
        lock.lock()
        cancelled = true
        let active = process
        lock.unlock()
        if let active, active.isRunning { active.interrupt() }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run(source: URL, destination: URL, duration: Double,
             progress: @escaping (Double, Double, Double) -> Void) throws {
        let ffmpeg = try ConverterCore.executable("ffmpeg")
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).partial.mp4")
        tempURL = temporary
        var completed = false
        defer {
            if !completed { try? FileManager.default.removeItem(at: temporary) }
            if sleepAssertion != 0 { IOPMAssertionRelease(sleepAssertion) }
        }
        guard !isCancelled else { throw ConverterError.message("Cancelled") }
        let assertionResult = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                           "PS5 video conversion" as CFString, &sleepAssertion)
        if assertionResult != kIOReturnSuccess { sleepAssertion = 0 }

        let job = Process()
        job.executableURL = ffmpeg
        job.arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-stats_period", "0.25",
                         "-progress", "pipe:1", "-i", source.path,
                         "-map", "0:v:0", "-map", "0:a?", "-c", "copy", "-n", temporary.path]
        let stdout = Pipe()
        let stderr = Pipe()
        job.standardOutput = stdout
        job.standardError = stderr
        lock.lock()
        process = job
        lock.unlock()
        try job.run()
        if isCancelled { job.interrupt() }

        let start = Date()
        let errorLock = NSLock()
        var errorText = ""
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                errorLock.lock()
                errorText += String(decoding: chunk, as: UTF8.self)
                if errorText.count > 12_000 { errorText = String(errorText.suffix(12_000)) }
                errorLock.unlock()
            }
        }
        var buffer = ""
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { return }
            buffer += String(decoding: chunk, as: UTF8.self)
            while let newline = buffer.firstIndex(of: "\n") {
                let line = String(buffer[..<newline])
                buffer.removeSubrange(...newline)
                if line.hasPrefix("out_time=") {
                    let clock = String(line.dropFirst("out_time=".count))
                    let components = clock.split(separator: ":").compactMap { Double($0) }
                    if components.count == 3 {
                        let seconds = components[0] * 3600 + components[1] * 60 + components[2]
                        let elapsed = Date().timeIntervalSince(start)
                        let written = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.doubleValue ?? 0
                        progress(min(1, max(0, seconds / max(duration, 1))), elapsed, written / max(elapsed, 0.01))
                    }
                }
            }
        }
        job.waitUntilExit()
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        process = nil
        let didCancel = cancelled
        lock.unlock()
        if didCancel { throw ConverterError.message("Cancelled") }
        if job.terminationStatus != 0 {
            errorLock.lock()
            let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            errorLock.unlock()
            throw ConverterError.message("FFmpeg failed: \(detail.isEmpty ? "unknown error" : detail)")
        }
        guard FileManager.default.fileExists(atPath: temporary.path) else {
            throw ConverterError.message("FFmpeg completed without creating an output file.")
        }
        completed = true
        let elapsed = Date().timeIntervalSince(start)
        let written = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.doubleValue ?? 0
        progress(1, elapsed, written / max(elapsed, 0.01))
    }

}
