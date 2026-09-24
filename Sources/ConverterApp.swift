import SwiftUI
import UniformTypeIdentifiers
import AppKit

private enum JobState: String {
    case inspecting = "Inspecting"
    case ready = "Ready"
    case converting = "Converting"
    case verifying = "Checking output"
    case done = "Done"
    case failed = "Needs attention"
    case cancelled = "Cancelled"
}

private struct ConversionJob: Identifiable {
    let id: UUID
    let source: URL
    var info: MediaInfo?
    var state: JobState = .inspecting
    var progress: Double = 0
    var elapsed: Double = 0
    var throughput: Double = 0
    var output: URL?
    var detail: String = "Reading codecs…"
}

@MainActor
private final class ConverterModel: ObservableObject {
    @Published var jobs: [ConversionJob] = []
    @Published var destination: URL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory())
    @Published var isTargeted = false
    @Published var log: [String] = []
    @Published var running = false
    @Published var queuedStart = false

    private var session: RemuxSession?
    private var activeID: UUID?

    var readyCount: Int { jobs.filter { $0.state == .ready }.count }

    func add(_ urls: [URL]) {
        for source in urls where source.isFileURL {
            guard !jobs.contains(where: { $0.source.standardizedFileURL == source.standardizedFileURL }) else { continue }
            let id = UUID()
            jobs.append(ConversionJob(id: id, source: source))
            record("Added \(source.lastPathComponent)")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { () -> MediaInfo in
                    let info = try ConverterCore.inspect(source)
                    try ConverterCore.checkEligibility(info)
                    return info
                }
                DispatchQueue.main.async {
                    guard let self, let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                    switch result {
                    case .success(let info):
                        self.jobs[index].info = info
                        self.jobs[index].state = .ready
                        let video = info.video
                        let sound = info.audio.isEmpty ? "no audio" : info.audio.map(\.codec).joined(separator: ", ")
                        self.jobs[index].detail = "\(video.width) × \(video.height - video.cropBottom) · \(video.codec.uppercased()) · \(sound) · \(ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))"
                        self.record("Ready: \(source.lastPathComponent) — \(self.jobs[index].detail)")
                        if self.queuedStart { self.runNext() }
                    case .failure(let error):
                        self.jobs[index].state = .failed
                        self.jobs[index].detail = error.localizedDescription
                        self.record("Skipped \(source.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func start() {
        queuedStart = true
        runNext()
    }

    private func runNext() {
        guard !running, let index = jobs.firstIndex(where: { $0.state == .ready }),
              let info = jobs[index].info else {
            if !jobs.contains(where: { $0.state == .inspecting || $0.state == .ready }) { queuedStart = false }
            return
        }
        guard destination.isFileURL else { return }
        let id = jobs[index].id
        let source = jobs[index].source
        let folder = destination
        let output = ConverterCore.destination(for: source, in: folder)
        let currentSession = RemuxSession()
        activeID = id
        session = currentSession
        running = true
        jobs[index].state = .converting
        jobs[index].detail = "Saving to \(output.lastPathComponent)"
        record("Converting \(source.lastPathComponent) → \(output.path)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () -> URL in
                defer { if let temp = currentSession.tempURL { try? FileManager.default.removeItem(at: temp) } }
                guard FileManager.default.fileExists(atPath: folder.path) else {
                    throw ConverterError.message("Destination folder does not exist.")
                }
                try ConverterCore.checkFreeSpace(source: info, folder: folder)
                try currentSession.run(source: source, destination: output, duration: info.duration) { fraction, seconds, bytesPerSecond in
                    DispatchQueue.main.async {
                        guard let self, let row = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                        self.jobs[row].progress = fraction
                        self.jobs[row].elapsed = seconds
                        self.jobs[row].throughput = bytesPerSecond
                    }
                }
                DispatchQueue.main.async {
                    guard let self, let row = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                    self.jobs[row].state = .verifying
                }
                guard let temporary = currentSession.tempURL else {
                    throw ConverterError.message("Temporary output is missing.")
                }
                try ConverterCore.validate(source: info, output: temporary)
                guard !currentSession.isCancelled else { throw ConverterError.message("Cancelled") }
                guard !FileManager.default.fileExists(atPath: output.path) else {
                    throw ConverterError.message("Destination file appeared during conversion. It was not overwritten.")
                }
                try FileManager.default.moveItem(at: temporary, to: output)
                return output
            }
            DispatchQueue.main.async {
                guard let self, let row = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                switch result {
                case .success(let finished):
                    self.jobs[row].state = .done
                    self.jobs[row].progress = 1
                    self.jobs[row].output = finished
                    self.jobs[row].detail = "Saved to \(finished.path)"
                    self.record("Completed \(finished.path) in \(Int(self.jobs[row].elapsed)) seconds")
                case .failure(let error):
                    self.jobs[row].state = error.localizedDescription == "Cancelled" ? .cancelled : .failed
                    self.jobs[row].detail = error.localizedDescription
                    self.record("Stopped \(source.lastPathComponent): \(error.localizedDescription)")
                }
                self.running = false
                self.session = nil
                self.activeID = nil
                if self.queuedStart { self.runNext() }
            }
        }
    }

    func cancel() {
        queuedStart = false
        session?.cancel()
        record("Cancelling current conversion")
    }

    func remove(_ id: UUID) {
        guard activeID != id else { return }
        jobs.removeAll { $0.id == id }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .video, .data]
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        if panel.runModal() == .OK, let selected = panel.url { destination = selected }
    }

    private func record(_ line: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        log.append("[\(stamp)] \(line)")
    }
}

private struct ContentView: View {
    @StateObject private var model = ConverterModel()
    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "film.stack.fill")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.blue)
                    .frame(width: 46, height: 46)
                    .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("PS Convert").font(.system(size: 24, weight: .semibold))
                    Text("Original quality MP4 for DaVinci Resolve")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("View log") { showLog = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 9) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 27))
                    .foregroundStyle(.blue)
                Text("Drop WebM videos here")
                    .font(.headline)
                Text("Video and audio are copied into MP4 without re-encoding.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Choose Videos…") { model.chooseFiles() }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 3)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 142)
            .background(model.isTargeted ? Color.blue.opacity(0.11) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(model.isTargeted ? Color.blue : Color.secondary.opacity(0.22),
                              style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $model.isTargeted) { providers in
                for provider in providers {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { model.add([url]) } }
                    }
                }
                return !providers.isEmpty
            }

            HStack(spacing: 12) {
                Text("Save to").foregroundStyle(.secondary)
                Text(model.destination.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 6)
                Button("Change…") { model.chooseDestination() }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Text("Queue").font(.headline)
                Text("\(model.jobs.count)").foregroundStyle(.secondary)
                Spacer()
                if model.running { ProgressView().controlSize(.small) }
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.jobs) { job in
                        jobRow(job)
                    }
                }
            }
            .frame(minHeight: 120)

            Divider()
            HStack {
                Text("Sources stay untouched. Finished files appear only after validation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.running {
                    Button("Cancel Current") { model.cancel() }
                }
                Button("Convert \(model.readyCount > 0 ? "(\(model.readyCount))" : "")") { model.start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.readyCount == 0 || model.running)
            }
        }
        .padding(24)
        .frame(minWidth: 760, minHeight: 590)
        .sheet(isPresented: $showLog) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Conversion log").font(.headline)
                    Spacer()
                    Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.log.joined(separator: "\n"), forType: .string) }
                    Button("Done") { showLog = false }
                }
                ScrollView {
                    Text(model.log.joined(separator: "\n"))
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(20)
            .frame(minWidth: 650, minHeight: 380)
        }
    }

    private func jobRow(_ job: ConversionJob) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Image(systemName: job.state == .done ? "checkmark.circle.fill" :
                      job.state == .failed ? "exclamationmark.circle.fill" : "film")
                    .foregroundStyle(job.state == .done ? .green : job.state == .failed ? .orange : .blue)
                Text(job.source.lastPathComponent)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(job.state.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let output = job.output {
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                        .buttonStyle(.borderless)
                }
                if job.state != .converting && job.state != .verifying {
                    Button { model.remove(job.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Remove from queue")
                }
            }
            Text(job.detail)
                .font(.caption)
                .foregroundStyle(job.state == .failed ? .orange : .secondary)
                .lineLimit(2)
                .textSelection(.enabled)
            if job.state == .converting || job.state == .verifying {
                ProgressView(value: job.progress)
                Text("\(Int(job.progress * 100))% · \(Int(job.elapsed)) sec elapsed" +
                     (job.throughput > 0 ? " · \(ByteCountFormatter.string(fromByteCount: Int64(job.throughput), countStyle: .file))/s" : "") +
                     (job.progress > 0.02 && job.progress < 0.99 ? " · about \(Int(job.elapsed * (1 - job.progress) / job.progress)) sec left" : ""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }
}

@main
struct PSConvertApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .windowStyle(.titleBar)
    }
}
