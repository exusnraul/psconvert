import Foundation
import IOKit.pwr_mgt

struct ConversionProgress {
    var fraction: Double
    var elapsed: Double
    /// Multiple of realtime reported by FFmpeg (2.0 = twice as fast as playback).
    var speed: Double
    var bytesWritten: Int64
}

/// Runs one FFmpeg job into a hidden temporary file, with progress, cancellation and sleep prevention.
final class ConversionSession: @unchecked Sendable {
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

    func run(plan: EncodePlan, destination: URL, progress: @escaping (ConversionProgress) -> Void) throws {
        let ffmpeg = try ConverterCore.executable("ffmpeg")
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent).\(UUID().uuidString).partial.\(plan.fileExtension)")
        tempURL = temporary
        var completed = false
        defer {
            if !completed { try? FileManager.default.removeItem(at: temporary) }
            if sleepAssertion != 0 { IOPMAssertionRelease(sleepAssertion); sleepAssertion = 0 }
        }
        guard !isCancelled else { throw ConverterError.message("Cancelled") }
        let assertionResult = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                           "PS Convert video conversion" as CFString, &sleepAssertion)
        if assertionResult != kIOReturnSuccess { sleepAssertion = 0 }

        let job = Process()
        job.executableURL = ffmpeg
        job.arguments = plan.arguments + ["-n", temporary.path]
        job.standardInput = FileHandle.nullDevice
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
            guard !chunk.isEmpty else { return }
            errorLock.lock()
            errorText += String(decoding: chunk, as: UTF8.self)
            if errorText.count > 12_000 { errorText = String(errorText.suffix(12_000)) }
            errorLock.unlock()
        }
        let duration = max(plan.expectedDuration, 0.1)
        var buffer = ""
        var speed = 0.0
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { return }
            buffer += String(decoding: chunk, as: UTF8.self)
            while let newline = buffer.firstIndex(of: "\n") {
                let line = String(buffer[..<newline])
                buffer.removeSubrange(...newline)
                if line.hasPrefix("speed="), let value = Double(line.dropFirst(6).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "x", with: "")) {
                    speed = value
                } else if line.hasPrefix("out_time_us="), let micros = Double(line.dropFirst(12)), micros >= 0 {
                    let written = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
                    progress(ConversionProgress(fraction: min(1, micros / 1_000_000 / duration),
                                                elapsed: Date().timeIntervalSince(start),
                                                speed: speed, bytesWritten: written))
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
        let written = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
        progress(ConversionProgress(fraction: 1, elapsed: Date().timeIntervalSince(start), speed: speed, bytesWritten: written))
    }
}

enum FrameGrabber {
    static var cacheFolder: URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PSConvert", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes one frame at `time` through the given filter chain as PNG or JPEG (by extension).
    static func grab(source: URL, at time: Double, filters: [String], to output: URL) throws {
        var args = ["-hide_banner", "-nostdin", "-loglevel", "error"]
        if time > 0 { args += ["-ss", String(format: "%.3f", time)] }
        args += ["-i", source.path, "-frames:v", "1", "-an"]
        if !filters.isEmpty { args += ["-vf", filters.joined(separator: ",")] }
        // 8-bit RGB so both sides of a comparison are color-managed the same way (16-bit PNGs display differently).
        args += output.pathExtension == "jpg" ? ["-q:v", "3"] : ["-pix_fmt", "rgb24"]
        args += ["-update", "1", "-y", output.path]
        try ConverterCore.runTool("ffmpeg", args)
    }
}
