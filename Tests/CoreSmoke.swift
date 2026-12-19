import Foundation

/// Usage: CoreSmoke source output-folder [--preset instant|edit|youtube1440|youtube4K] [--prores]
///        [--audio original|pcm|aac] [--loudness] [--deband] [--denoise] [--sharpen 0.4] [--trim start end] [--keep]
@main
struct CoreSmoke {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { throw ConverterError.message("Usage: CoreSmoke source output-folder [options]") }
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let source = URL(fileURLWithPath: args[1])
        let folder = URL(fileURLWithPath: args[2])
        var settings = ConversionSettings()
        if let name = value("--preset") {
            guard let preset = Preset(rawValue: name) else { throw ConverterError.message("Unknown preset \(name)") }
            settings.preset = preset
        }
        if args.contains("--prores") { settings.editCodec = .proresLT }
        if let name = value("--audio"), let mode = AudioMode(rawValue: name) { settings.audio = mode }
        settings.loudness = args.contains("--loudness")
        settings.deband = args.contains("--deband")
        settings.denoise = args.contains("--denoise")
        settings.sharpen = Double(value("--sharpen") ?? "0") ?? 0
        var trim = TrimRange()
        if let index = args.firstIndex(of: "--trim"), index + 2 < args.count {
            trim.start = Double(args[index + 1]) ?? 0
            trim.end = Double(args[index + 2])
        }

        let info = try ConverterCore.inspect(source)
        let plan = try Planner.make(info: info, settings: settings, trim: trim)
        try ConverterCore.checkFreeSpace(needed: Int64(plan.estimate.bytes.upperBound), folder: folder)
        let output = ConverterCore.destination(for: source, in: folder, suffix: plan.suffix, fileExtension: plan.fileExtension)
        let keep = args.contains("--keep")
        defer { if !keep { try? FileManager.default.removeItem(at: output) } }
        let session = ConversionSession()
        defer { if let temp = session.tempURL { try? FileManager.default.removeItem(at: temp) } }
        print("Settings: \(settings.shortDescription)")
        print("ffmpeg \(plan.arguments.joined(separator: " "))")
        var last = ConversionProgress(fraction: 0, elapsed: 0, speed: 0, bytesWritten: 0)
        try session.run(plan: plan, destination: output) { last = $0 }
        guard let temp = session.tempURL else { throw ConverterError.message("No temporary output") }
        try ConverterCore.validate(plan: plan, source: info, output: temp)
        try FileManager.default.moveItem(at: temp, to: output)
        let size = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.doubleValue ?? 0
        let estimate = plan.estimate
        print(String(format: "OK %@  %.1fs (%.2fx realtime, estimate %.1fs)  %.1f MB (estimate %.1f–%.1f MB)",
                     output.lastPathComponent, last.elapsed, plan.expectedDuration / max(last.elapsed, 0.01), estimate.seconds,
                     size / 1e6, estimate.bytes.lowerBound / 1e6, estimate.bytes.upperBound / 1e6))
    }
}
