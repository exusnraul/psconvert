import SwiftUI
import AppKit
import UserNotifications

enum JobState: String {
    case inspecting = "Inspecting"
    case ready = "Ready"
    case converting = "Converting"
    case verifying = "Checking output"
    case done = "Done"
    case failed = "Needs attention"
    case cancelled = "Cancelled"

    var isActive: Bool { self == .converting || self == .verifying }
}

struct ConversionJob: Identifiable {
    let id = UUID()
    let source: URL
    var info: MediaInfo?
    var thumbnail: NSImage?
    var state: JobState = .inspecting
    var progress = 0.0
    var elapsed = 0.0
    var speed = 0.0
    var bytesWritten: Int64 = 0
    var output: URL?
    var detail = "Reading video details…"
    var trim = TrimRange()
    var usedSettings: ConversionSettings?
    var fromWatchFolder = false
}

@MainActor
final class ConverterModel: ObservableObject {
    @Published var jobs: [ConversionJob] = []
    @Published var settings: ConversionSettings { didSet { persist() } }
    @Published var destination: URL { didSet { persist() } }
    @Published var watchFolder: URL? { didSet { persist(); restartWatcher() } }
    @Published var autoConvert: Bool { didSet { persist() } }
    @Published var isTargeted = false
    @Published var log: [String] = []
    @Published private(set) var running = false
    @Published private(set) var queuedStart = false

    private var session: ConversionSession?
    private var activeID: UUID?
    private var watcher: FolderWatcher?
    private var completedThisRun = 0
    private var failedThisRun = 0
    private let defaults = UserDefaults.standard

    init() {
        if let data = defaults.data(forKey: "settings"), let saved = try? JSONDecoder().decode(ConversionSettings.self, from: data) {
            settings = saved
        } else {
            settings = ConversionSettings()
        }
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
        destination = defaults.string(forKey: "destination").map { URL(fileURLWithPath: $0) } ?? movies
        watchFolder = defaults.string(forKey: "watchFolder").map { URL(fileURLWithPath: $0) }
        autoConvert = defaults.bool(forKey: "autoConvert")
        restartWatcher()
        AppDelegate.modelReady = true
        if !AppDelegate.pendingURLs.isEmpty {
            let pending = AppDelegate.pendingURLs
            AppDelegate.pendingURLs = []
            DispatchQueue.main.async { self.add(pending) }
        }
        NotificationCenter.default.addObserver(forName: .openVideos, object: nil, queue: .main) { [weak self] note in
            guard let urls = note.object as? [URL] else { return }
            MainActor.assumeIsolated { self?.add(urls) }
        }
    }

    // MARK: Queue state

    var readyCount: Int { jobs.filter { $0.state == .ready }.count }
    var hasFinished: Bool { jobs.contains { [.done, .failed, .cancelled].contains($0.state) } }

    func estimate(for job: ConversionJob, settings: ConversionSettings? = nil) -> Estimate? {
        guard let info = job.info else { return nil }
        let chosen = settings ?? self.settings
        let start = max(0, job.trim.start)
        let length = max(0, min(job.trim.end ?? info.duration, info.duration) - start)
        return Planner.estimate(info: info, settings: chosen, length: length)
    }

    var queueEstimate: Estimate? {
        let estimates = jobs.filter { $0.state == .ready }.compactMap { estimate(for: $0) }
        guard !estimates.isEmpty else { return nil }
        let low = estimates.reduce(0) { $0 + $1.bytes.lowerBound }
        let high = estimates.reduce(0) { $0 + $1.bytes.upperBound }
        return Estimate(bytes: low...high, seconds: estimates.reduce(0) { $0 + $1.seconds })
    }

    /// Why the current mode can't handle this file, shown before converting.
    func blocker(for job: ConversionJob) -> String? {
        guard settings.preset == .instant, let info = job.info else { return nil }
        return ConverterCore.instantIssue(info, copyAudio: settings.effectiveAudio == .original)
            .map { $0 + " Edit-ready can convert it." }
    }

    // MARK: Adding files

    func add(_ urls: [URL], fromWatchFolder: Bool = false) {
        for source in urls where source.isFileURL {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
                add(videos(in: source), fromWatchFolder: fromWatchFolder)
                continue
            }
            // Skip files already waiting or converting; finished ones may be added again for another mode.
            guard !jobs.contains(where: { $0.source.standardizedFileURL == source.standardizedFileURL
                && ![.done, .failed, .cancelled].contains($0.state) }) else { continue }
            var job = ConversionJob(source: source)
            job.fromWatchFolder = fromWatchFolder
            let id = job.id
            jobs.append(job)
            record("Added \(source.lastPathComponent)\(fromWatchFolder ? " from watch folder" : "")")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try ConverterCore.inspect(source) }
                var thumbnail: NSImage?
                if case .success(let info) = result {
                    let file = FrameGrabber.cacheFolder.appendingPathComponent("\(id.uuidString)-thumb.jpg")
                    try? FrameGrabber.grab(source: source, at: min(info.duration * 0.35, 120), filters: ["scale=320:-2"], to: file)
                    thumbnail = NSImage(contentsOf: file)
                }
                DispatchQueue.main.async {
                    guard let self, let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                    switch result {
                    case .success(let info):
                        self.jobs[index].info = info
                        self.jobs[index].thumbnail = thumbnail
                        self.jobs[index].state = .ready
                        self.jobs[index].detail = ""
                        self.record("Ready: \(source.lastPathComponent) — \(Format.mediaSummary(info))")
                        if self.queuedStart || (fromWatchFolder && self.autoConvert) { self.start() }
                    case .failure(let error):
                        self.jobs[index].state = .failed
                        self.jobs[index].detail = error.localizedDescription
                        self.record("Skipped \(source.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func videos(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return enumerator.compactMap { $0 as? URL }
            .filter { FolderWatcher.videoExtensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.contains(".partial.") }
            .sorted { $0.path < $1.path }
    }

    // MARK: Converting

    func start() {
        if !queuedStart {
            completedThisRun = 0
            failedThisRun = 0
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        queuedStart = true
        runNext()
    }

    private func runNext() {
        guard !running else { return }
        guard let index = jobs.firstIndex(where: { $0.state == .ready }), let info = jobs[index].info else {
            if !jobs.contains(where: { $0.state == .inspecting }) { finishQueue() }
            return
        }
        let id = jobs[index].id
        let source = jobs[index].source
        let folder = destination
        let chosen = settings
        jobs[index].usedSettings = chosen

        let plan: EncodePlan
        do {
            plan = try Planner.make(info: info, settings: chosen, trim: jobs[index].trim)
        } catch {
            fail(index: index, error.localizedDescription)
            runNext()
            return
        }
        let output = ConverterCore.destination(for: source, in: folder, suffix: plan.suffix, fileExtension: plan.fileExtension)
        watcher?.ignore(output)
        let currentSession = ConversionSession()
        activeID = id
        session = currentSession
        running = true
        jobs[index].state = .converting
        jobs[index].progress = 0
        jobs[index].detail = "Saving as \(output.lastPathComponent)"
        record("Converting \(source.lastPathComponent) → \(output.path) [\(chosen.shortDescription)]")
        updateDockBadge()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () -> URL in
                defer { if let temp = currentSession.tempURL { try? FileManager.default.removeItem(at: temp) } }
                guard FileManager.default.fileExists(atPath: folder.path) else {
                    throw ConverterError.message("The destination folder no longer exists.")
                }
                try ConverterCore.checkFreeSpace(needed: Int64(plan.estimate.bytes.upperBound * 1.1), folder: folder)
                try currentSession.run(plan: plan, destination: output) { update in
                    DispatchQueue.main.async {
                        guard let self, let row = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                        self.jobs[row].progress = update.fraction
                        self.jobs[row].elapsed = update.elapsed
                        self.jobs[row].speed = update.speed
                        self.jobs[row].bytesWritten = update.bytesWritten
                        self.updateDockBadge()
                    }
                }
                DispatchQueue.main.async {
                    guard let self, let row = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                    self.jobs[row].state = .verifying
                }
                guard let temporary = currentSession.tempURL else { throw ConverterError.message("Temporary output is missing.") }
                try ConverterCore.validate(plan: plan, source: info, output: temporary)
                guard !currentSession.isCancelled else { throw ConverterError.message("Cancelled") }
                guard !FileManager.default.fileExists(atPath: output.path) else {
                    throw ConverterError.message("A file with the same name appeared during conversion. It was not overwritten.")
                }
                try FileManager.default.moveItem(at: temporary, to: output)
                return output
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                self.session = nil
                self.activeID = nil
                if let row = self.jobs.firstIndex(where: { $0.id == id }) {
                    switch result {
                    case .success(let finished):
                        self.jobs[row].state = .done
                        self.jobs[row].progress = 1
                        self.jobs[row].output = finished
                        let size = (try? FileManager.default.attributesOfItem(atPath: finished.path)[.size] as? NSNumber)?.int64Value ?? 0
                        self.jobs[row].detail = "Saved \(finished.lastPathComponent) · \(Format.bytes(size)) · \(Format.clock(self.jobs[row].elapsed))"
                        self.completedThisRun += 1
                        self.record("Completed \(finished.path) in \(Format.clock(self.jobs[row].elapsed))")
                    case .failure(let error):
                        if error.localizedDescription == "Cancelled" {
                            self.jobs[row].state = .cancelled
                            self.jobs[row].detail = "Cancelled. Incomplete output was removed."
                            self.record("Cancelled \(source.lastPathComponent)")
                        } else {
                            self.fail(index: row, error.localizedDescription)
                        }
                    }
                }
                self.updateDockBadge()
                if self.queuedStart { self.runNext() }
            }
        }
    }

    private func fail(index: Int, _ message: String) {
        jobs[index].state = .failed
        jobs[index].detail = message
        failedThisRun += 1
        record("Stopped \(jobs[index].source.lastPathComponent): \(message)")
    }

    private func finishQueue() {
        guard queuedStart else { return }
        queuedStart = false
        updateDockBadge()
        guard completedThisRun + failedThisRun > 0 else { return }
        let body = failedThisRun == 0
            ? "\(completedThisRun) video\(completedThisRun == 1 ? "" : "s") ready in \(destination.lastPathComponent)."
            : "\(completedThisRun) finished, \(failedThisRun) need attention."
        notify(title: "Conversion finished", body: body)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    func cancel() {
        queuedStart = false
        session?.cancel()
        record("Cancelling current conversion")
    }

    func retry(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].info != nil, !jobs[index].state.isActive else { return }
        jobs[index].state = .ready
        jobs[index].progress = 0
        jobs[index].output = nil
        jobs[index].detail = ""
    }

    func remove(_ id: UUID) {
        guard activeID != id else { return }
        jobs.removeAll { $0.id == id }
    }

    func clearFinished() {
        jobs.removeAll { [.done, .failed, .cancelled].contains($0.state) }
    }

    func setTrim(_ trim: TrimRange, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].trim = trim
    }

    // MARK: Panels and folders

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.movie, .video, .data]
        panel.message = "Choose PS5 recordings, or a folder of them"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func chooseDestination() {
        if let folder = pickFolder(start: destination, message: "Choose where converted videos are saved") { destination = folder }
    }

    func chooseWatchFolder() {
        if let folder = pickFolder(start: watchFolder ?? destination, message: "New recordings that appear in this folder are added to the queue") {
            watchFolder = folder
        }
    }

    private func pickFolder(start: URL, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = start
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let folder = watchFolder else { return }
        let next = FolderWatcher(root: folder) { [weak self] files in
            MainActor.assumeIsolated { self?.add(files, fromWatchFolder: true) }
        }
        next.start()
        watcher = next
        record("Watching \(folder.path) for new recordings")
    }

    // MARK: Feedback

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func updateDockBadge() {
        let remaining = jobs.filter { $0.state == .ready || $0.state.isActive }.count
        if running, let job = jobs.first(where: { $0.id == activeID }) {
            NSApp.dockTile.badgeLabel = "\(Int(job.progress * 100))%"
        } else {
            NSApp.dockTile.badgeLabel = remaining > 0 && queuedStart ? "\(remaining)" : nil
        }
    }

    func record(_ line: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        log.append("[\(stamp)] \(line)")
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "settings") }
        defaults.set(destination.path, forKey: "destination")
        defaults.set(watchFolder?.path, forKey: "watchFolder")
        defaults.set(autoConvert, forKey: "autoConvert")
    }
}

extension Notification.Name {
    static let openVideos = Notification.Name("PSConvert.openVideos")
}

enum Format {
    static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    static func bytes(_ value: Double) -> String { bytes(Int64(value)) }

    static func byteRange(_ range: ClosedRange<Double>) -> String {
        if range.upperBound <= range.lowerBound * 1.08 { return "≈ " + bytes(range.upperBound) }
        return "\(bytes(range.lowerBound)) – \(bytes(range.upperBound))"
    }

    /// 38:23 or 1:02:05
    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// "about 4 min", "about 1 hr 10 min", "under a minute"
    static func duration(_ seconds: Double) -> String {
        if seconds < 50 { return "under a minute" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) min" }
        return "about \(minutes / 60) hr \(minutes % 60) min"
    }

    static func parseClock(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        let parts = trimmed.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    static func resolutionName(_ height: Int) -> String {
        switch height {
        case 2160: "4K"
        case 1440: "1440p"
        case 1080: "1080p"
        case 720: "720p"
        default: "\(height)p"
        }
    }

    static func mediaSummary(_ info: MediaInfo) -> String {
        let video = info.video
        return "\(video.displayWidth)×\(video.displayHeight) · \(video.codec.uppercased()) · \(String(format: "%.1f", Double(info.videoBitRate) / 1e6)) Mbps · \(clock(info.duration)) · \(bytes(info.size))"
    }
}
