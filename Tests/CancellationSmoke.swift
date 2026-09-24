import Foundation

@main
struct CancellationSmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw ConverterError.message("Usage: CancellationSmoke source.webm output-folder")
        }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let info = try ConverterCore.inspect(source)
        let destination = folder.appendingPathComponent("cancel-test-\(UUID().uuidString).mp4")
        let session = RemuxSession()
        let cancelled = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            Thread.sleep(forTimeInterval: 0.15)
            session.cancel()
            cancelled.signal()
        }
        do {
            try session.run(source: source, destination: destination, duration: info.duration) { _, _, _ in }
            throw ConverterError.message("Cancellation did not stop conversion")
        } catch {
            cancelled.wait()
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
