import Foundation

@main
struct CancellationSmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw ConverterError.message("Usage: CancellationSmoke source output-folder")
        }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let info = try ConverterCore.inspect(source)
        var settings = ConversionSettings()
        settings.preset = .youtube4K
        let plan = try Planner.make(info: info, settings: settings, trim: TrimRange())
        let destination = folder.appendingPathComponent("cancel-test-\(UUID().uuidString).mp4")
        let session = ConversionSession()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.0) { session.cancel() }
        do {
            try session.run(plan: plan, destination: destination) { _ in }
            throw ConverterError.message("Cancellation did not stop conversion")
        } catch {
            guard error.localizedDescription == "Cancelled" else { throw error }
            if let temp = session.tempURL, FileManager.default.fileExists(atPath: temp.path) {
                throw ConverterError.message("Temporary output remained after cancellation")
            }
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                throw ConverterError.message("Final output appeared after cancellation")
            }
            print("Cancellation stopped the job and removed incomplete output")
        }
    }
}
