import Foundation

@main
struct CoreSmoke {
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            throw ConverterError.message("Usage: CoreSmoke source.webm output-folder [--keep]")
        }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let keep = CommandLine.arguments.contains("--keep")
        let info = try ConverterCore.inspect(source)
        try ConverterCore.checkEligibility(info)
        try ConverterCore.checkFreeSpace(source: info, folder: folder)
        let output = ConverterCore.destination(for: source, in: folder)
        defer { if !keep { try? FileManager.default.removeItem(at: output) } }
        let session = RemuxSession()
        defer { if let temp = session.tempURL { try? FileManager.default.removeItem(at: temp) } }
        let start = Date()
        try session.run(source: source, destination: output, duration: info.duration) { fraction, _, _ in
            if fraction >= 1 { print("Remux complete") }
        }
        guard let temp = session.tempURL else { throw ConverterError.message("No temporary output") }
        try ConverterCore.validate(source: info, output: temp)
        try FileManager.default.moveItem(at: temp, to: output)
        print("Validated \(output.path) in \(String(format: "%.2f", Date().timeIntervalSince(start))) seconds")
    }
}
