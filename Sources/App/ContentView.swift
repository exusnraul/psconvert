import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Theme {
    static let blue = Color(red: 0.18, green: 0.48, blue: 1.0)
    static let teal = Color(red: 0.10, green: 0.83, blue: 0.77)
    static let accent = LinearGradient(colors: [blue, teal], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let card = Color(nsColor: .controlBackgroundColor)
}

struct ContentView: View {
    @StateObject private var model = ConverterModel()
    @State private var showLog = false
    @State private var previewJob: ConversionJob?

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
                .frame(width: 340)
            Divider()
            VStack(spacing: 0) {
                header
                if model.jobs.isEmpty {
                    DropZone(model: model, large: true)
                        .padding(24)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(model.jobs) { job in
                                JobCard(model: model, job: job, onPreview: { previewJob = job })
                            }
                            DropZone(model: model, large: false)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 4)
                    }
                }
                footer
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 1040, minHeight: 700)
        .ignoresSafeArea(edges: .top)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $model.isTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.add([url]) } }
                }
            }
            return !providers.isEmpty
        }
        .onReceive(NotificationCenter.default.publisher(for: .chooseVideos)) { _ in model.chooseFiles() }
        .sheet(isPresented: $showLog) { LogSheet(model: model, isPresented: $showLog) }
        .sheet(item: $previewJob) { job in
            PreviewSheet(job: job, settings: model.settings) { previewJob = nil }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Queue").font(.system(size: 22, weight: .bold))
                Text(model.jobs.isEmpty ? "Add PS5 recordings to get started"
                     : "\(model.jobs.count) video\(model.jobs.count == 1 ? "" : "s") · settings on the left apply to videos that haven't started")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.hasFinished {
                Button("Clear Finished") { model.clearFinished() }
            }
            Button { model.chooseFiles() } label: { Label("Add Videos", systemImage: "plus") }
            Button { showLog = true } label: { Image(systemName: "list.bullet.rectangle") }
                .help("Conversion log")
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.top, 38)
        .padding(.bottom, 14)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.settings.shortDescription)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Group {
                        if let estimate = model.queueEstimate {
                            Text("\(model.readyCount) ready · output \(Format.byteRange(estimate.bytes)) · \(Format.duration(estimate.seconds)) on this Mac")
                        } else {
                            Text("Sources are never modified. Finished files appear only after they pass an output check.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if model.running {
                    Button("Stop") { model.cancel() }
                        .controlSize(.large)
                }
                Button {
                    model.start()
                } label: {
                    Label(model.readyCount > 0 ? "Convert \(model.readyCount)" : "Convert", systemImage: "play.fill")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.readyCount == 0 || model.running)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .background(.bar)
    }
}

// MARK: - Sidebar

struct SettingsSidebar: View {
    @ObservedObject var model: ConverterModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("PS Convert").font(.system(size: 19, weight: .bold))
                        Text("PS5 captures for Resolve & YouTube")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                SidebarSection("Mode") {
                    VStack(spacing: 8) {
                        ForEach(Preset.allCases) { preset in
                            ModeCard(preset: preset, settings: model.settings, selected: model.settings.preset == preset) {
                                withAnimation(.easeOut(duration: 0.15)) { model.settings.preset = preset }
                            }
                        }
                    }
                }

                SidebarSection("Picture") { pictureControls }
                SidebarSection("Sound") { soundControls }

                SidebarSection("Save to") {
                    FolderRow(url: model.destination, buttonTitle: "Change…") { model.chooseDestination() }
                }

                SidebarSection("Watch folder") { watchControls }
            }
            .padding(.horizontal, 18)
            .padding(.top, 38)
            .padding(.bottom, 20)
        }
        .background(.regularMaterial)
    }

    @ViewBuilder private var pictureControls: some View {
        if model.settings.preset == .instant {
            Note(symbol: "lock.fill", text: "Instant copies the original video untouched. Pick another mode to crop, clean up or upscale.")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if model.settings.preset == .edit {
                    Picker("Codec", selection: $model.settings.editCodec) {
                        ForEach(EditCodec.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(model.settings.editCodec == .hevc
                         ? "Hardware-encoded, visually lossless, about 2× the source size."
                         : "Classic editing codec. Very large files (about 1.5 GB a minute) and slower to make.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                OptionToggle(title: "Smooth banding", detail: "Removes stepped gradients in dark skies and fog.", isOn: $model.settings.deband)
                OptionToggle(title: "Reduce noise and blocks", detail: "Light cleanup of compression artifacts.", isOn: $model.settings.denoise)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Sharpen")
                        Spacer()
                        Text(model.settings.sharpen == 0 ? "Off" : "\(Int(model.settings.sharpen * 100))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.settings.sharpen, in: 0...0.8, step: 0.1)
                    Text("Adds crispness. Larger files; keep it low for upscales.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var soundControls: some View {
        let audio = Binding(get: { model.settings.effectiveAudio }, set: { model.settings.audio = $0 })
        VStack(alignment: .leading, spacing: 10) {
            if model.settings.allowedAudio.count > 1 {
                Picker("Audio", selection: audio) {
                    ForEach(model.settings.allowedAudio) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } else {
                Text(model.settings.effectiveAudio.title)
            }
            Text(audioCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
            OptionToggle(title: "Even out loudness", detail: "Normalizes to −14 LUFS, YouTube's playback level.",
                         isOn: $model.settings.loudness)
                .disabled(model.settings.effectiveAudio == .original)
        }
    }

    private var audioCaption: String {
        switch model.settings.effectiveAudio {
        case .original: "PS5 Opus audio copied bit-for-bit."
        case .pcm: "Lossless from the original. No further loss when editing or exporting."
        case .aac: "High-bitrate AAC. Plays everywhere."
        }
    }

    @ViewBuilder private var watchControls: some View {
        if let folder = model.watchFolder {
            VStack(alignment: .leading, spacing: 10) {
                FolderRow(url: folder, buttonTitle: "Stop") { model.watchFolder = nil }
                OptionToggle(title: "Convert automatically", detail: "New recordings start converting with the settings above.",
                             isOn: $model.autoConvert)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Point this at your PS5 USB export folder. New recordings are added to the queue as they appear.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Choose Folder…") { model.chooseWatchFolder() }
            }
        }
    }
}

struct SidebarSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(0.6)
            content
        }
    }
}

struct ModeCard: View {
    let preset: Preset
    let settings: ConversionSettings
    let selected: Bool
    let action: () -> Void

    private var chips: [String] {
        switch preset {
        case .instant: ["Lossless", "Seconds"]
        case .edit: ["Visually lossless", settings.editCodec == .hevc ? "~2.5× realtime" : "~0.5× realtime"]
        case .youtube1440: ["2560×1440", "~1.5× realtime"]
        case .youtube4K: ["3840×2160", "~0.8× realtime"]
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: preset.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(selected ? .white : Theme.blue)
                    .frame(width: 34, height: 34)
                    .background {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.blue.opacity(0.12)))
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.title).font(.headline)
                    Text(preset.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        ForEach(chips, id: \.self) { chip in
                            Text(chip)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card.opacity(selected ? 1 : 0.55), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.secondary.opacity(0.15)),
                                  lineWidth: selected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help(preset == .instant ? preset.summary : "Speeds measured on an Apple M1 with 1080p60 PS5 footage")
    }
}

struct OptionToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

struct FolderRow: View {
    let url: URL
    let buttonTitle: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(Theme.blue)
            VStack(alignment: .leading, spacing: 0) {
                Text(url.lastPathComponent).lineLimit(1)
                Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Button(buttonTitle, action: action).controlSize(.small)
        }
        .padding(10)
        .background(Theme.card.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
        .help(url.path)
    }
}

struct Note: View {
    let symbol: String
    let text: String
    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Drop zone and log

struct DropZone: View {
    @ObservedObject var model: ConverterModel
    let large: Bool

    var body: some View {
        Group {
            if large {
                VStack(spacing: 14) {
                    Image(systemName: "square.and.arrow.down.on.square")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Theme.accent)
                    Text("Drop PS5 recordings here").font(.title2.weight(.semibold))
                    Text("WebM or MP4 files, or a whole folder. Nothing is uploaded; everything runs on this Mac.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Choose Videos…") { model.chooseFiles() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .padding(.top, 4)
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle")
                    Text("Drop more videos anywhere in the window")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
            }
        }
        .background(model.isTargeted ? Theme.blue.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(model.isTargeted ? Theme.blue : Color.secondary.opacity(0.25),
                              style: StrokeStyle(lineWidth: model.isTargeted ? 2 : 1, dash: [7, 6]))
        }
    }
}

struct LogSheet: View {
    @ObservedObject var model: ConverterModel
    @Binding var isPresented: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Conversion log").font(.headline)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.log.joined(separator: "\n"), forType: .string)
                }
                Button("Done") { isPresented = false }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                Text(model.log.joined(separator: "\n"))
                    .font(.system(.callout, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 420)
    }
}
