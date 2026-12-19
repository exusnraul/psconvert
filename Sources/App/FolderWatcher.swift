import Foundation

/// Polls a folder (and its subfolders, as PS5 USB exports nest by game) for new video files.
/// A file is reported once its size has stopped changing, so half-copied recordings are skipped.
final class FolderWatcher: @unchecked Sendable {
    static let videoExtensions: Set<String> = ["webm", "mp4", "mkv", "mov", "m4v"]

    let root: URL
    private let queue = DispatchQueue(label: "PSConvert.FolderWatcher")
    private var timer: DispatchSourceTimer?
    private var lastSizes: [String: Int64] = [:]
    private var reported = Set<String>()
    private let onNewFiles: ([URL]) -> Void

    init(root: URL, onNewFiles: @escaping ([URL]) -> Void) {
        self.root = root
        self.onNewFiles = onNewFiles
    }

    func start() {
        queue.async { [self] in
            // Files already present when watching starts are not converted.
            for (path, _) in scan() { reported.insert(path) }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + 4, repeating: 4)
            source.setEventHandler { [weak self] in self?.poll() }
            source.resume()
            timer = source
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    /// Never report this path (used for files the app itself writes).
    func ignore(_ url: URL) {
        queue.async { [self] in reported.insert(url.standardizedFileURL.path) }
    }

    private func poll() {
        var ready: [URL] = []
        var sizes: [String: Int64] = [:]
        for (path, size) in scan() where !reported.contains(path) {
            sizes[path] = size
            if size > 0, lastSizes[path] == size {
                reported.insert(path)
                ready.append(URL(fileURLWithPath: path))
            }
        }
        lastSizes = sizes
        if !ready.isEmpty {
            let files = ready.sorted { $0.path < $1.path }
            DispatchQueue.main.async { self.onNewFiles(files) }
        }
    }

    private func scan() -> [(String, Int64)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [(String, Int64)] = []
        for case let url as URL in enumerator {
            if enumerator.level > 5 { enumerator.skipDescendants(); continue }
            guard Self.videoExtensions.contains(url.pathExtension.lowercased()),
                  !url.lastPathComponent.contains(".partial."),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            found.append((url.standardizedFileURL.path, Int64(values.fileSize ?? 0)))
        }
        return found
    }
}
