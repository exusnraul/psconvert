import SwiftUI
import AppKit

struct JobCard: View {
    @ObservedObject var model: ConverterModel
    let job: ConversionJob
    let onPreview: () -> Void
    @State private var showTrim = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            thumbnail
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(job.source.lastPathComponent)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(job.source.path)
                    if job.fromWatchFolder {
                        Image(systemName: "eye").font(.caption).foregroundStyle(.secondary).help("Added by the watch folder")
                    }
                    Spacer(minLength: 8)
                    StatusPill(state: job.state)
                }
                if let info = job.info { badges(info) }
                status
                actions
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(job.state.isActive ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.secondary.opacity(0.12)),
                              lineWidth: job.state.isActive ? 1.5 : 1)
        }
    }

    private var thumbnail: some View {
        ZStack(alignment: .bottomTrailing) {
            if let image = job.thumbnail {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color.secondary.opacity(0.12))
                    .overlay { if job.state == .inspecting { ProgressView().controlSize(.small) } else { Image(systemName: "film").foregroundStyle(.secondary) } }
            }
            if let info = job.info {
                Text(Format.clock(info.duration))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                    .padding(5)
            }
        }
        .frame(width: 168, height: 94)
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private func badges(_ info: MediaInfo) -> some View {
        let video = info.video
        var items: [(String, Color?)] = [
            (Format.resolutionName(video.displayHeight), nil),
            ("\(Int(video.frameRate.rounded())) fps", nil),
            (video.codec.uppercased() + (video.bitDepth > 8 ? " \(video.bitDepth)-bit" : ""), nil),
            (String(format: "%.1f Mbps", Double(info.videoBitRate) / 1e6), nil),
            (video.isHDR ? "HDR" : "SDR", video.isHDR ? .orange : nil),
        ]
        if info.audio.isEmpty {
            items.append(("No audio", .orange))
        } else if info.audio.count == 1, let audio = info.audio.first {
            items.append(("\(audio.codec.capitalized) · \(audio.channels == 2 ? "stereo" : audio.channels == 1 ? "mono" : "\(audio.channels) ch")", nil))
        } else {
            items.append(("\(info.audio.count) audio tracks", nil))
        }
        items.append((Format.bytes(info.size), nil))
        if job.trim.isActive {
            items.append(("Trim \(Format.clock(job.trim.start))–\(Format.clock(job.trim.end ?? info.duration))", Theme.blue))
        }
        return FlowLayout(spacing: 5) {
            ForEach(items, id: \.0) { item in
                Text(item.0)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(item.1 ?? .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((item.1 ?? .secondary).opacity(0.12), in: Capsule())
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch job.state {
        case .inspecting:
            Text(job.detail).font(.callout).foregroundStyle(.secondary)
        case .ready:
            if let blocker = model.blocker(for: job) {
                Label(blocker, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else if let estimate = model.estimate(for: job) {
                Text("\(model.settings.preset.title): output \(Format.byteRange(estimate.bytes)) · \(Format.duration(estimate.seconds))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .converting, .verifying:
            VStack(alignment: .leading, spacing: 5) {
                if job.state == .verifying {
                    ProgressView().progressViewStyle(.linear)
                } else {
                    ProgressView(value: job.progress).tint(Theme.blue)
                }
                Text(progressLine)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .done:
            Label(job.detail, systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
                .lineLimit(2)
        case .failed:
            Text(job.detail)
                .font(.callout)
                .foregroundStyle(.orange)
                .lineLimit(4)
                .textSelection(.enabled)
        case .cancelled:
            Text(job.detail).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var progressLine: String {
        if job.state == .verifying { return "Checking the output file…" }
        var parts = ["\(Int(job.progress * 100))%", "\(Format.clock(job.elapsed)) elapsed"]
        if job.speed > 0 { parts.append(String(format: "%.1f× realtime", job.speed)) }
        if job.progress > 0.02 && job.progress < 0.995 {
            parts.append(Format.duration(job.elapsed * (1 - job.progress) / job.progress) + " left")
        }
        if job.bytesWritten > 0 { parts.append(Format.bytes(job.bytesWritten) + " written") }
        if let used = job.usedSettings { parts.append(used.preset.title) }
        return parts.joined(separator: " · ")
    }

    private var actions: some View {
        HStack(spacing: 14) {
            if job.info != nil {
                Button { onPreview() } label: { Label("Preview", systemImage: "rectangle.split.2x1") }
                    .help("Compare a frame before and after the current settings")
            }
            if job.info != nil && !job.state.isActive {
                Button { showTrim = true } label: { Label("Trim", systemImage: "scissors") }
                    .popover(isPresented: $showTrim, arrowEdge: .bottom) {
                        TrimEditor(job: job, instant: model.settings.preset == .instant) { trim in
                            model.setTrim(trim, for: job.id)
                            showTrim = false
                        }
                    }
            }
            if let output = job.output {
                Button { NSWorkspace.shared.activateFileViewerSelecting([output]) } label: { Label("Show in Finder", systemImage: "folder") }
                Button { NSWorkspace.shared.open(output) } label: { Label("Open", systemImage: "play.rectangle") }
            }
            if job.state == .failed || job.state == .cancelled || job.state == .done, job.info != nil {
                Button { model.retry(job.id) } label: {
                    Label(job.state == .done ? "Convert Again" : "Retry", systemImage: "arrow.clockwise")
                }
            }
            Spacer()
            if !job.state.isActive {
                Button { model.remove(job.id) } label: { Image(systemName: "xmark") }
                    .help("Remove from queue")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .labelStyle(.titleAndIcon)
    }
}

struct StatusPill: View {
    let state: JobState
    private var color: Color {
        switch state {
        case .inspecting, .cancelled: .secondary
        case .ready: Theme.blue
        case .converting, .verifying: Theme.teal
        case .done: .green
        case .failed: .orange
        }
    }
    var body: some View {
        Text(state.rawValue)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct TrimEditor: View {
    let job: ConversionJob
    let instant: Bool
    let onSave: (TrimRange) -> Void
    @State private var startText = ""
    @State private var endText = ""

    private var duration: Double { job.info?.duration ?? 0 }
    private var start: Double? { startText.isEmpty ? 0 : Format.parseClock(startText) }
    private var end: Double? { endText.isEmpty ? duration : Format.parseClock(endText) }
    private var problem: String? {
        guard let start, let end else { return "Use minutes:seconds, like 12:30." }
        if end > duration + 0.5 { return "The video is only \(Format.clock(duration)) long." }
        if end - start < 0.5 { return "The end must come after the start." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trim").font(.headline)
            HStack(spacing: 10) {
                field("Start", text: $startText, placeholder: "0:00")
                Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 16)
                field("End", text: $endText, placeholder: Format.clock(duration))
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            } else if let start, let end {
                Text("Keeps \(Format.clock(end - start)) of \(Format.clock(duration)).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if instant {
                Text("Instant mode cuts at the nearest keyframe, so it may start a moment early.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Clear") { onSave(TrimRange()) }
                Spacer()
                Button("Apply") {
                    guard let start, let end else { return }
                    onSave(TrimRange(start: start, end: end >= duration - 0.05 ? nil : end))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            startText = job.trim.start > 0 ? Format.clock(job.trim.start) : ""
            endText = job.trim.end.map(Format.clock) ?? ""
        }
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .frame(width: 110)
        }
    }
}

/// Wraps children onto new lines when they run out of width.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width && !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
