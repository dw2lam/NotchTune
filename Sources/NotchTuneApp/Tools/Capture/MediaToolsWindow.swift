import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MediaToolsWindow: NSObject, NSWindowDelegate {
    let model: MediaToolsModel
    var onClose: (() -> Void)?
    private var window: NSWindow?

    init(model: MediaToolsModel) { self.model = model }

    func show() {
        if window == nil {
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: MediaToolsView.size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = "Media Tools"
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(white: 0.09, alpha: 1)
            window.minSize = MediaToolsView.size
            window.delegate = self
            window.contentView = NSHostingView(rootView: MediaToolsView(model: model).environment(\.levelLook, .saved()))
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        onClose?()
    }
}

struct MediaToolsView: View {
    static let size = CGSize(width: 740, height: 500)
    static let types: [UTType] = [.image, .movie, .audio]

    @Bindable var model: MediaToolsModel
    @State private var isTargeted = false
    @State private var trimming: MediaItem?

    var body: some View {
        VStack(spacing: 0) {
            if model.items.isEmpty {
                MediaDropZone(isTargeted: isTargeted, choose: choose)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    files
                    Divider().overlay(V6Palette.paper.opacity(0.06))
                    options.frame(width: 300)
                }
                Divider().overlay(V6Palette.paper.opacity(0.06))
                MediaFooter(model: model)
            }
        }
        .padding(.top, 34)
        .frame(minWidth: Self.size.width, minHeight: Self.size.height)
        .background(Color(white: 0.09))
        .foregroundStyle(V6Palette.paper)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in model.add(urls) } isTargeted: { isTargeted = $0 }
        .sheet(item: $trimming) { item in
            MediaTrimSheet(url: item.url) { trim in
                if let trim { model.setTrim(trim, for: item.id) }
                trimming = nil
            }
        }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.items.count == 1 ? "1 file" : "\(model.items.count) files")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.6))
                Spacer()
                Button("Add…", action: choose)
                Button("Clear", action: model.clear)
            }
            .disabled(model.isRunning)
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.items) { item in
                        MediaFileRow(
                            item: item, isUsed: model.operation.takes(item.kind), isLocked: model.isRunning,
                            trim: item.kind == .image ? nil : { trimming = item }, untrim: { model.setTrim(nil, for: item.id) },
                            reveal: { model.outlet.reveal([$0]) }, remove: { model.remove(item.id) }
                        )
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(V6Palette.paper.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .padding(8)
            }
        }
    }

    private var options: some View {
        ScrollView {
            MediaOptionsView(model: model)
                .padding(16)
                .padding(.top, -6)
        }
        .disabled(model.isRunning)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Self.types
        panel.prompt = "Add"
        if panel.runModal() == .OK { model.add(panel.urls) }
    }
}

struct MediaDropZone: View {
    let isTargeted: Bool
    let choose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(V6Palette.paper.opacity(0.7))
                .padding(.bottom, 4)
            Text("Drop images, video or sound here")
                .font(.system(size: 15, weight: .semibold))
            Text("Everything is converted on this Mac. Your originals stay as they are.")
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper.opacity(0.55))
            Button("Choose Files…", action: choose)
                .controlSize(.large)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(V6Palette.paper.opacity(isTargeted ? 0.09 : 0.03))
                .strokeBorder(V6Palette.paper.opacity(isTargeted ? 0.6 : 0.18), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
        }
    }
}

struct MediaFileRow: View {
    let item: MediaItem
    let isUsed: Bool
    let isLocked: Bool
    /// nil for images.
    let trim: (() -> Void)?
    let untrim: () -> Void
    let reveal: (URL) -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 14))
                .foregroundStyle(V6Palette.paper.opacity(0.75))
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(V6Palette.paper.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if case .done(let url, _) = item.state {
                button("Show in Finder", "folder") { reveal(url) }
            }
            if !isLocked {
                if let trim { button("Trim", "scissors", action: trim) }
                button("Remove", "xmark", action: remove)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .opacity(isUsed ? 1 : 0.4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var detail: some View {
        switch item.state {
        case .waiting:
            HStack(spacing: 4) {
                Text(item.size.formatted(.byteCount(style: .file)))
                if let trim = item.trim {
                    Text("· trimmed to \(Duration.seconds(trim.length).formatted(.units(allowed: [.minutes, .seconds], width: .narrow, fractionalPart: .show(length: 1))))")
                    if !isLocked { Button("Undo trim", action: untrim).buttonStyle(.link) }
                }
            }
            .foregroundStyle(V6Palette.paper.opacity(0.55))
        case .working(let part):
            LevelMeter(level: part)
                .padding(.vertical, 3)
                .padding(.trailing, 8)
                .accessibilityElement()
                .accessibilityLabel("Progress")
                .accessibilityValue(part.formatted(.percent.precision(.fractionLength(0))))
        case .done(_, let size):
            Text("\(item.size.formatted(.byteCount(style: .file))) → \(size.formatted(.byteCount(style: .file)))\(Self.saving(from: item.size, to: size))")
                .foregroundStyle(IslandDesignPalette.Status.completed)
        case .failed(let reason):
            Text(reason).foregroundStyle(IslandDesignPalette.Status.waitingForApproval)
        }
    }

    /// ", 62% smaller", or nothing when it isn't.
    static func saving(from old: Int64, to new: Int64) -> String {
        guard old > 0, new < old else { return "" }
        let percent = Int((1 - Double(new) / Double(old)) * 100)
        return percent > 0 ? ", \(percent)% smaller" : ""
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.65))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title), \(item.url.lastPathComponent)")
    }
}

struct MediaOptionsView: View {
    @Bindable var model: MediaToolsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.operations.count > 1 {
                Picker("What to do", selection: $model.operation) {
                    ForEach(model.operations, id: \.self) { operation in
                        Text(title(operation)).tag(operation)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            switch model.operation {
            case .image: image
            case .text: note("Finds the text in each image and saves it as a text file.")
            case .video: video
            case .gif: gif
            case .sound: sound
            }
        }
        .font(.system(size: 12))
    }

    /// With pictures and video together, "Convert" alone says too little.
    private func title(_ operation: MediaOperation) -> String {
        switch operation {
        case .image: "Convert images"
        case .text: "Read text in images"
        case .video: "Convert video"
        case .gif: "Make a GIF"
        case .sound: "Get the sound"
        }
    }

    @ViewBuilder private var image: some View {
        row("Format") {
            Picker("Format", selection: $model.image.format) {
                ForEach(MediaImageOptions.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        if model.image.format.hasQuality {
            row("Quality") {
                Picker("Quality", selection: $model.image.quality) {
                    ForEach(MediaImageOptions.qualities, id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
            }
        }
        row("Resize") {
            Picker("Resize", selection: $model.image.resize) {
                Text("No").tag(MediaImageOptions.Resize.none)
                Text("Longest side").tag(MediaImageOptions.Resize.longest)
                Text("Width").tag(MediaImageOptions.Resize.width)
                Text("Height").tag(MediaImageOptions.Resize.height)
            }
        }
        if model.image.resize != .none {
            row("Up to") {
                Picker("Up to", selection: $model.image.side) {
                    ForEach(MediaImageOptions.sides, id: \.self) { Text(verbatim: "\($0) px").tag($0) }
                }
            }
        }
        row("Remove location and camera info") {
            Toggle("Remove location and camera info", isOn: $model.image.stripsMetadata).toggleStyle(.switch).controlSize(.mini)
        }
        row("Watermark") {
            TextField("None", text: $model.image.watermark).textFieldStyle(.roundedBorder)
        }
        row("Logo") {
            if let logo = model.image.logo {
                Button(logo.lastPathComponent) { model.image.logo = nil }
                    .lineLimit(1)
                    .help("Remove the logo")
            } else {
                Button("Choose…", action: chooseLogo)
            }
        }
        if !model.image.watermark.isEmpty || model.image.logo != nil {
            row("Position") {
                Picker("Position", selection: $model.image.place) {
                    Text("Top left").tag(MediaImageOptions.Place.topLeft)
                    Text("Top right").tag(MediaImageOptions.Place.topRight)
                    Text("Center").tag(MediaImageOptions.Place.center)
                    Text("Bottom left").tag(MediaImageOptions.Place.bottomLeft)
                    Text("Bottom right").tag(MediaImageOptions.Place.bottomRight)
                }
            }
            row("Strength") {
                Picker("Strength", selection: $model.image.opacity) {
                    ForEach(MediaImageOptions.opacities, id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
            }
        }
    }

    @ViewBuilder private var video: some View {
        row("Quality") {
            Picker("Quality", selection: $model.video.quality) {
                Text("High").tag(MediaVideoOptions.Quality.high)
                Text("Balanced").tag(MediaVideoOptions.Quality.balanced)
                Text("Small file").tag(MediaVideoOptions.Quality.small)
                Text("Fit a size").tag(MediaVideoOptions.Quality.target)
                Text("Original").tag(MediaVideoOptions.Quality.original)
            }
        }
        if model.video.quality == .target {
            row("At most") {
                Picker("At most", selection: $model.video.targetMB) {
                    ForEach(MediaVideoOptions.targets, id: \.self) { Text("\($0) MB").tag($0) }
                }
            }
        }
        row("File type") {
            Picker("File type", selection: $model.video.container) {
                Text("MP4").tag(RecordingFormat.Container.mp4)
                Text("MOV").tag(RecordingFormat.Container.mov)
            }
        }
        if model.video.quality == .original {
            note("Only trims or changes the file type. Fast, with no loss of quality.")
        } else {
            row("Encoding") {
                Picker("Encoding", selection: $model.video.codec) {
                    Text("H.264").tag(RecordingFormat.Codec.h264)
                    Text("HEVC").tag(RecordingFormat.Codec.hevc)
                }
            }
            row("Longest side") {
                Picker("Longest side", selection: $model.video.maxSide) {
                    ForEach(MediaVideoOptions.sides, id: \.self) { Text(verbatim: $0 == 0 ? "Same" : "\($0) px").tag($0) }
                }
            }
            row("Frame rate") {
                Picker("Frame rate", selection: $model.video.maxFrameRate) {
                    ForEach(MediaVideoOptions.frameRates, id: \.self) { Text($0 == 0 ? "Same" : "\($0) fps").tag($0) }
                }
            }
        }
        row("Keep the sound") {
            Toggle("Keep the sound", isOn: $model.video.keepsSound).toggleStyle(.switch).controlSize(.mini)
        }
    }

    @ViewBuilder private var gif: some View {
        row("Width") {
            Picker("Width", selection: $model.gif.width) {
                ForEach(MediaGIFOptions.widths, id: \.self) { Text(verbatim: "\($0) px").tag($0) }
            }
        }
        row("Frame rate") {
            Picker("Frame rate", selection: $model.gif.frameRate) {
                ForEach(MediaGIFOptions.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
            }
        }
        row("Loop") {
            Toggle("Loop", isOn: $model.gif.loops).toggleStyle(.switch).controlSize(.mini)
        }
        note("At this frame rate a GIF can be up to \(RecordingClock.label(Double(MediaGIFOptions.maxFrames / model.gif.frameRate))) long.")
    }

    @ViewBuilder private var sound: some View {
        row("Format") {
            Picker("Format", selection: $model.soundFormat) {
                ForEach(MediaSoundFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
    }

    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .foregroundStyle(V6Palette.paper.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            control()
                .labelsHidden()
                .frame(maxWidth: 140, alignment: .trailing)
        }
        .frame(minHeight: 22)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(V6Palette.paper.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK { model.image.logo = panel.url }
    }
}

struct MediaFooter: View {
    @Bindable var model: MediaToolsModel

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Next to the original") { model.folder = nil }
                Button("Choose a folder…", action: chooseFolder)
            } label: {
                Label(model.folder?.lastPathComponent ?? "Next to the original", systemImage: "folder")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Save to")
            Toggle("Show in Finder when done", isOn: $model.revealsWhenDone)
                .toggleStyle(.checkbox)
            Spacer()
            if model.isRunning {
                LevelMeter(level: model.progress, height: 6)
                    .frame(width: 110)
                    .accessibilityElement()
                    .accessibilityLabel("Progress")
                    .accessibilityValue(model.progress.formatted(.percent.precision(.fractionLength(0))))
                Button("Cancel", action: model.cancel)
                    .controlSize(.large)
            } else {
                Button(title, action: model.run)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.ready.isEmpty)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var title: String {
        let count = model.ready.count
        return count > 1 ? "\(model.operation.title) (\(count))" : model.operation.title
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK { model.folder = panel.url }
    }
}

/// macOS's own trimming bar.
struct MediaTrimSheet: View {
    let url: URL
    let done: @MainActor (MediaTrim?) -> Void
    @State private var hasBegun = false
    @State private var isUnreadable = false

    var body: some View {
        MediaTrimPlayer(url: url, began: { hasBegun = true }, done: done)
            .frame(width: 680, height: 430)
            .background(.black)
            .overlay {
                // The bar has its own Cancel, but it never comes for a file
                // macOS can't play.
                if !hasBegun {
                    VStack(spacing: 12) {
                        Text(isUnreadable ? MediaFailure.unreadable.message : "Opening…")
                        Button("Cancel") { done(nil) }
                            .keyboardShortcut(.cancelAction)
                    }
                    .foregroundStyle(V6Palette.paper)
                    .environment(\.colorScheme, .dark)
                }
            }
            .task { isUnreadable = await !Self.plays(url) }
    }

    static func plays(_ url: URL) async -> Bool {
        (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
    }
}

private struct MediaTrimPlayer: NSViewRepresentable {
    let url: URL
    let began: @MainActor () -> Void
    let done: @MainActor (MediaTrim?) -> Void

    @MainActor
    final class Coordinator {
        var ready: NSKeyValueObservation?
        var hasBegun = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        let coordinator = context.coordinator, began = began, done = done
        coordinator.ready = view.observe(\.canBeginTrimming, options: [.initial, .new]) { view, _ in
            Task { @MainActor in
                guard view.canBeginTrimming, !coordinator.hasBegun else { return }
                coordinator.hasBegun = true
                began()
                let button = await view.beginTrimming()
                view.player?.pause()
                guard button == .okButton, let item = view.player?.currentItem else { return done(nil) }
                let start = item.reversePlaybackEndTime, end = item.forwardPlaybackEndTime
                done(MediaTrim(
                    start: start.isNumeric ? start.seconds : 0, end: end.isNumeric ? end.seconds : item.duration.seconds
                ))
            }
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.ready = nil
        view.player?.pause()
        view.player = nil
    }
}
