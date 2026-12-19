import SwiftUI
import AppKit

/// Before/after comparison of one frame with the current picture settings.
struct PreviewSheet: View {
    let job: ConversionJob
    let settings: ConversionSettings
    let onClose: () -> Void

    @State private var time: Double = 0
    @State private var before: NSImage?
    @State private var after: NSImage?
    @State private var loading = false
    @State private var error: String?
    @State private var actualPixels = false
    @State private var split: CGFloat = 0.5
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize = .zero
    @State private var renderID = 0

    private var info: MediaInfo? { job.info }
    private var changesPicture: Bool { info.map { !Planner.videoFilters($0, settings).isEmpty } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview").font(.title3.weight(.semibold))
                    Text("\(job.source.lastPathComponent) · \(settings.shortDescription)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Picker("Zoom", selection: $actualPixels) {
                    Text("Fit").tag(false)
                    Text("Actual Pixels").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .labelsHidden()
                Button("Done", action: onClose).keyboardShortcut(.defaultAction)
            }

            ZStack {
                Rectangle().fill(Color.black)
                if let before, let after {
                    CompareView(before: before, after: after, actualPixels: actualPixels, split: $split, pan: $pan, panStart: $panStart)
                }
                if loading {
                    ProgressView().controlSize(.large).padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                if let error {
                    Text(error).foregroundStyle(.orange).padding()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .frame(minHeight: 420)

            HStack(spacing: 12) {
                Image(systemName: "timeline.selection").foregroundStyle(.secondary)
                Slider(value: $time, in: 0...max(1, (info?.duration ?? 1) - 0.5)) { editing in
                    if !editing { render() }
                }
                Text(Format.clock(time)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }

            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(minWidth: 980, idealWidth: 1100, minHeight: 680, idealHeight: 760)
        .onAppear {
            time = min((info?.duration ?? 0) * 0.35, max(0, (info?.duration ?? 1) - 1))
            render()
        }
        .onChange(of: actualPixels) { _ in pan = .zero; panStart = .zero }
    }

    private var footnote: String {
        guard changesPicture else {
            return settings.preset == .instant
                ? "Instant mode copies the original video, so the picture is identical on both sides."
                : "These settings keep the picture as it is (cropped to the true frame). The encoder adds no visible loss: measured at about 50 dB PSNR."
        }
        var text = "Left: the original"
        if settings.preset.targetHeight != nil { text += ", enlarged the way a normal player would (bicubic)" }
        text += ". Right: PS Convert's processing. Drag the divider to compare; use Actual Pixels to inspect detail, and drag to pan."
        text += " Encoding adds no visible loss on top (about 50 dB PSNR in tests)."
        return text
    }

    private func render() {
        guard let info else { return }
        renderID += 1
        let id = renderID
        loading = true
        error = nil
        let at = time
        let source = job.source
        let afterFilters = Planner.videoFilters(info, settings)
        let size = Planner.outputSize(info, settings)
        let beforeFilters = size.height != info.video.displayHeight ? ["scale=\(size.width):\(size.height):flags=bicubic"] : []
        DispatchQueue.global(qos: .userInitiated).async {
            let stamp = "\(job.id.uuidString)-\(id)"
            let beforeURL = FrameGrabber.cacheFolder.appendingPathComponent("\(stamp)-before.png")
            let afterURL = FrameGrabber.cacheFolder.appendingPathComponent("\(stamp)-after.png")
            let result = Result { () -> (NSImage, NSImage) in
                try FrameGrabber.grab(source: source, at: at, filters: beforeFilters, to: beforeURL)
                if afterFilters.isEmpty {
                    try FileManager.default.copyItem(at: beforeURL, to: afterURL)
                } else {
                    try FrameGrabber.grab(source: source, at: at, filters: afterFilters, to: afterURL)
                }
                guard let first = NSImage(contentsOf: beforeURL), let second = NSImage(contentsOf: afterURL) else {
                    throw ConverterError.message("Could not read the preview frames.")
                }
                return (first, second)
            }
            try? FileManager.default.removeItem(at: beforeURL)
            try? FileManager.default.removeItem(at: afterURL)
            DispatchQueue.main.async {
                guard id == renderID else { return }
                loading = false
                switch result {
                case .success(let images): before = images.0; after = images.1
                case .failure(let failure): error = failure.localizedDescription
                }
            }
        }
    }
}

struct CompareView: View {
    let before: NSImage
    let after: NSImage
    let actualPixels: Bool
    @Binding var split: CGFloat
    @Binding var pan: CGSize
    @Binding var panStart: CGSize

    /// Image size in points such that one image pixel maps to one screen pixel.
    private var pixelSize: CGSize {
        let rep = after.representations.first
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let width = CGFloat(rep?.pixelsWide ?? Int(after.size.width))
        let height = CGFloat(rep?.pixelsHigh ?? Int(after.size.height))
        return CGSize(width: width / scale, height: height / scale)
    }

    var body: some View {
        GeometryReader { geometry in
            let box = geometry.size
            ZStack(alignment: .topLeading) {
                layer(after, in: box)
                layer(before, in: box)
                    .mask(alignment: .leading) { Rectangle().frame(width: box.width * split) }
                divider(in: box)
                HStack {
                    tag("Before")
                    Spacer()
                    tag("After")
                }
                .padding(12)
            }
            .frame(width: box.width, height: box.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(actualPixels ? panGesture(box: box) : nil)
        }
    }

    /// Draws a frame strictly inside `box` (a Canvas never overflows onto surrounding controls).
    private func layer(_ image: NSImage, in box: CGSize) -> some View {
        let rect: CGRect
        if actualPixels {
            let size = pixelSize
            let offset = clampedPan(box: box)
            rect = CGRect(x: (box.width - size.width) / 2 + offset.width, y: (box.height - size.height) / 2 + offset.height,
                          width: size.width, height: size.height)
        } else {
            let scale = min(box.width / max(image.size.width, 1), box.height / max(image.size.height, 1))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            rect = CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height)
        }
        let drawn = Image(nsImage: image).interpolation(actualPixels ? .none : .high)
        return Canvas { context, _ in
            context.draw(drawn, in: rect)
        }
        .frame(width: box.width, height: box.height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func divider(in box: CGSize) -> some View {
        let x = box.width * split
        return ZStack {
            Rectangle().fill(.white).frame(width: 2, height: box.height).shadow(radius: 2)
            Circle().fill(.white).frame(width: 30, height: 30).shadow(radius: 3)
                .overlay { Image(systemName: "arrow.left.and.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.black) }
        }
        .position(x: x, y: box.height / 2)
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            split = min(1, max(0, value.location.x / max(box.width, 1)))
        })
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.55), in: Capsule())
    }

    private func clampedPan(box: CGSize) -> CGSize {
        let size = pixelSize
        let maxX = max(0, (size.width - box.width) / 2), maxY = max(0, (size.height - box.height) / 2)
        return CGSize(width: min(maxX, max(-maxX, pan.width)), height: min(maxY, max(-maxY, pan.height)))
    }

    private func panGesture(box: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                pan = CGSize(width: panStart.width + value.translation.width, height: panStart.height + value.translation.height)
            }
            .onEnded { _ in
                pan = clampedPan(box: box)
                panStart = pan
            }
    }
}
