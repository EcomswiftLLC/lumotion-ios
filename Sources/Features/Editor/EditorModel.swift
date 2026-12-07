import SwiftUI
import UIKit
import AVFoundation
import Combine

/// What the brush on the canvas is painting right now.
enum PaintTarget: Hashable {
    case flow(UUID)
    case anchors
    case cinemagraph
    case depth
    case effect(UUID)
}

enum PaintTool: String, CaseIterable, Identifiable {
    case paint, erase, arrow
    var id: String { rawValue }
}

/// The playback position and the current preview picture. They change about thirty times a second, so they live in their
/// own object that only the canvas and the transport bar observe. Everything else in the editor stays still while playing.
@MainActor
final class PlaybackState: ObservableObject {
    @Published var time: Double = 0
    @Published var frame: UIImage?
}

/// The state behind the editor: the project being edited, the engine that renders it, undo and redo, autosave, and the
/// playback clock that drives the live preview. Every change goes through `mutate`, so undo, redo, autosave and the
/// preview all see it.
@MainActor
final class EditorModel: ObservableObject {
    let store: ProjectStore
    let engine: RenderEngine
    let playback = PlaybackState()

    @Published private(set) var project: Project
    @Published private(set) var assets: SourceAssets

    /// Called whenever the project or its assets change, so a file exported earlier can be discarded.
    var onChange: (@MainActor () -> Void)?

    // Playback
    @Published var isPlaying: Bool
    @Published var showingOriginal = false

    /// Playback position in seconds. Not published: views that show it observe `playback`.
    var time: Double {
        get { playback.time }
        set { playback.time = newValue }
    }
    /// The current preview picture. Not published: views that show it observe `playback`.
    var frame: UIImage? { playback.frame }

    // Tools
    @Published var tool: EditorTool? {
        didSet {
            guard tool != oldValue else { return }
            if tool == nil || !(tool == .flow || tool == .depth || tool == .video || tool == .effects) { paintTarget = nil }
            markDirty()
        }
    }
    @Published var paintTarget: PaintTarget? {
        didSet { if paintTarget != oldValue { markDirty() } }
    }
    @Published var paintTool: PaintTool = .paint
    /// Brush radius as a fraction of the long edge, and feather 0...1.
    @Published var brushRadius: Double = 0.04
    @Published var brushFeather: Double = 0.5
    /// Depth value painted by the manual depth brush: 1 near, 0 far.
    @Published var depthValue: Double = 1

    // Selection
    @Published var selectedFlow: UUID?
    @Published var selectedArrow: Int?
    @Published var selectedEffect: UUID?
    @Published var selectedOverlay: UUID?
    @Published var selectedText: UUID?
    @Published var selectedSticker: UUID?

    // History
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var saveFailed = false
    @Published private(set) var maskBusy = false
    /// True once subject detection has run for this photo (it may still have found nothing).
    @Published private(set) var subjectChecked = false

    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    private var lastKey: String?
    private var lastKeyDate = Date.distantPast
    private var saveTask: Task<Void, Never>?

    // Preview clock
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var renderInFlight = false
    private var dirty = true
    private var scrubbing = false

    // Frames of the playing loop, kept so playback is smooth from the second time round.
    private var loopFrames: [Int: UIImage] = [:]
    private var loopEdge = 0
    private var loopGeneration = 0
    private var shownSlot = -1
    private var lastEdit: CFTimeInterval = 0
    private var memoryCancellable: AnyCancellable?
    private var loopBudget: Int = {
        let ram = Int(min(ProcessInfo.processInfo.physicalMemory, UInt64(Int.max / 4)))
        return min(220 * 1024 * 1024, ram / 100 * 5)
    }()
    @Published private(set) var peopleBusy = false
    private var peopleChecked = false

    init(project: Project, assets: SourceAssets, store: ProjectStore = .shared) {
        self.project = project
        self.assets = assets
        self.store = store
        let engine = RenderEngine(project: project, assets: assets)
        self.engine = engine
        self.memoryObserver = MemoryWarningObserver(engine: engine)
        self.isPlaying = !UIAccessibility.isReduceMotionEnabled
        memoryCancellable = NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.loopBudget /= 2
                    self.dropLoopFrames()
                }
            }
    }

    /// Drops the engine's caches when iOS reports low memory. Released together with the model.
    private let memoryObserver: MemoryWarningObserver

    // MARK: Derived

    var duration: Double { project.loop.clampedDuration }
    var isVideoProject: Bool { project.source.kind == .video }

    /// Width divided by height of the canvas, used to size the preview.
    var canvasAspect: Double {
        let size = engine.canvasSize(longEdge: 1000)
        return Double(size.width) / Double(max(1, size.height))
    }

    /// While painting, the preview shows the still, framed picture so strokes can be placed accurately.
    var displaysOriginal: Bool { showingOriginal || paintTarget != nil }

    // MARK: Changing the project

    /// Applies a change to the project. `key` groups quick repeated changes (a dial being dragged) into one undo step.
    func mutate(_ key: String? = nil, _ change: (inout Project) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        let now = Date()
        if let key, key == lastKey, now.timeIntervalSince(lastKeyDate) < 1.0 {
            // Same control, moments apart: stays one undo step.
        } else {
            undoStack.append(project)
            if undoStack.count > 120 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        lastKey = key
        lastKeyDate = now
        project = next
        projectChanged()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        project = previous
        lastKey = nil
        projectChanged()
        LMHaptics.tap()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        project = next
        lastKey = nil
        projectChanged()
        LMHaptics.tap()
    }

    private func projectChanged() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        syncAudioAsset()
        engine.update(project: project)
        dropLoopFrames()
        lastEdit = CACurrentMediaTime()
        ensureMasks()
        let length = project.loop.clampedDuration
        if time >= length { time = 0 }
        markDirty()
        scheduleSave()
        onChange?()
    }

    /// Keeps the audio file the engine plays in step with `project.audio`, including after undo and redo.
    private func syncAudioAsset() {
        var wanted: URL?
        if let name = project.audio?.fileName, !name.isEmpty {
            let url = store.fileURL(name, in: project.id)
            if FileManager.default.fileExists(atPath: url.path) { wanted = url }
        }
        guard wanted != assets.audioURL else { return }
        var next = assets
        next.audioURL = wanted
        assets = next
        engine.update(assets: next)
    }

    /// Adds a new audio file as one undoable step. Each file gets its own name, so undo can bring the previous one back.
    func attachAudio(from url: URL) throws {
        var spec = try store.attachAudio(from: url, to: project.id)
        let folder = store.folderURL(for: project.id)
        let ext = (spec.fileName as NSString).pathExtension
        let unique = "audio-\(UUID().uuidString.prefix(8).lowercased()).\(ext)"
        try FileManager.default.moveItem(at: folder.appendingPathComponent(spec.fileName), to: folder.appendingPathComponent(unique))
        spec.fileName = unique
        mutate { $0.audio = spec }
    }

    /// Deletes audio files in the project folder that the project no longer uses. Called when the editor closes, when undo is over.
    private func purgeUnusedAudio() {
        let folder = store.folderURL(for: project.id)
        let keep = project.audio?.fileName
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("audio") && name != keep {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// A binding to one value of the project. Changes made while a dial is dragged share one undo step.
    func binding<V: Equatable>(_ keyPath: WritableKeyPath<Project, V>) -> Binding<V> {
        let key = "\(keyPath)"
        return Binding(
            get: { self.project[keyPath: keyPath] },
            set: { newValue in self.mutate(key) { $0[keyPath: keyPath] = newValue } }
        )
    }

    /// A binding to one value of an element of an array in the project, found by id. Reading a removed element gives `fallback`.
    func binding<E: Identifiable, V: Equatable>(
        _ array: WritableKeyPath<Project, [E]>,
        id: E.ID,
        _ keyPath: WritableKeyPath<E, V>,
        fallback: V
    ) -> Binding<V> {
        let key = "\(array)/\(id)/\(keyPath)"
        return Binding(
            get: { self.project[keyPath: array].first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                self.mutate(key) { project in
                    guard let index = project[keyPath: array].firstIndex(where: { $0.id == id }) else { return }
                    project[keyPath: array][index][keyPath: keyPath] = newValue
                }
            }
        )
    }

    // MARK: Assets

    func update(assets newAssets: SourceAssets) {
        assets = newAssets
        engine.update(assets: newAssets)
        dropLoopFrames()
        markDirty()
        onChange?()
    }

    /// Looks for whatever the current settings need from the photo, so a preset works without visiting another panel.
    func ensureMasks() {
        let parallax = project.parallax
        if (parallax.enabled && parallax.depthSource == .subjectMask)
            || project.overlays.contains(where: { $0.enabled && $0.placement == .under }) {
            if !subjectChecked { ensureSubjectMask() }
        }
        if project.holdSubject { ensurePeopleMask() }
    }

    /// Finds the people in the photo the first time they have to be kept still.
    private func ensurePeopleMask() {
        guard assets.peopleMask == nil, !peopleBusy, !peopleChecked, let still = assets.proxy ?? assets.still else { return }
        peopleBusy = true
        Task {
            let mask = await MaskProvider.peopleMask(for: still)
            peopleBusy = false
            peopleChecked = true
            guard let mask else { return }
            var next = assets
            next.peopleMask = mask
            update(assets: next)
            store.savePeopleMask(mask, for: project.id)
        }
    }

    /// Finds the subject of the photo with Vision the first time something needs it. Does nothing when no subject is found.
    func ensureSubjectMask() {
        guard assets.subjectMask == nil, !maskBusy, let still = assets.still else { return }
        maskBusy = true
        Task {
            let mask = await MaskProvider.subjectMask(for: still)
            maskBusy = false
            subjectChecked = true
            guard let mask else { return }
            var next = assets
            next.subjectMask = mask
            update(assets: next)
            store.saveMasks(subject: mask, depth: assets.embeddedDepth, for: project.id)
        }
    }

    // MARK: Playback

    func startPreview() {
        guard link == nil else { return }
        let proxy = DisplayLinkProxy(self)
        let displayLink = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
        lastTimestamp = 0
        ensureMasks()
        markDirty()
    }

    func stopPreview() {
        link?.invalidate()
        link = nil
        // Gives the memory back, for example to an export.
        dropLoopFrames()
    }

    func markDirty() { dirty = true }

    func togglePlay() {
        isPlaying.toggle()
        if isPlaying { markDirty() }
        LMHaptics.tap()
    }

    func scrub(to newTime: Double, editing: Bool) {
        scrubbing = editing
        time = min(max(newTime, 0), max(duration - 0.001, 0))
        markDirty()
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let delta = lastTimestamp == 0 ? 0 : min(now - lastTimestamp, 0.25)
        lastTimestamp = now
        if isPlaying && !scrubbing && !displaysOriginal {
            time = (time + delta).truncatingRemainder(dividingBy: max(duration, 0.2))
            if !project.isMotionless {
                playLoopFrame()
                return
            }
        }
        if dirty && !renderInFlight { renderNow() }
    }

    // MARK: Loop frames

    private var slotCount: Int { max(1, Int((duration * 30).rounded())) }

    private func dropLoopFrames() {
        loopFrames.removeAll()
        loopGeneration += 1
        shownSlot = -1
    }

    /// The size the loop is kept at: the full preview size, or a little smaller when the whole loop would not fit.
    private var loopLongEdge: Int {
        let size = RenderEngine.canvasSize(for: project, longEdge: RenderQuality.preview.longEdge)
        let whole = size.width * size.height * 4 * slotCount
        guard whole > loopBudget else { return RenderQuality.preview.longEdge }
        let fitting = Double(RenderQuality.preview.longEdge) * (Double(loopBudget) / Double(whole)).squareRoot()
        return max(540, Int(fitting) - 2)
    }

    /// Shows the frame for the current time from the cache, or renders it. Spare time fills in the frames still missing.
    private func playLoopFrame() {
        // While a control is being dragged, speed matters more than detail and nothing is worth keeping yet.
        if CACurrentMediaTime() - lastEdit < 0.4 {
            if !renderInFlight { renderNow() }
            return
        }
        let count = slotCount
        let slot = min(count - 1, max(0, Int(time / max(duration, 0.2) * Double(count))))
        if let cached = loopFrames[slot] {
            if slot != shownSlot {
                playback.frame = cached
                shownSlot = slot
            }
            dirty = false
            guard !renderInFlight, loopFrames.count < min(count, loopCapacity(cached)) else { return }
            if let missing = (1..<count).lazy.map({ (slot + $0) % count }).first(where: { self.loopFrames[$0] == nil }) {
                renderLoopFrame(missing, show: false)
            }
        } else if !renderInFlight {
            renderLoopFrame(slot, show: true)
        }
    }

    private func loopCapacity(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return loopBudget / max(1, cg.bytesPerRow * cg.height)
    }

    private func renderLoopFrame(_ slot: Int, show: Bool) {
        renderInFlight = true
        dirty = false
        let engine = self.engine
        let generation = loopGeneration
        let at = Double(slot) / Double(slotCount) * duration
        // Always sharp: a frame that is slow to draw is drawn once and then replayed.
        let quality = RenderQuality(longEdge: loopLongEdge)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = engine.renderFrame(time: at, quality: quality)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.renderInFlight = false
                    guard let image, generation == self.loopGeneration else { return }
                    // Frames of different sizes are not mixed, or the picture would shift in sharpness while it plays.
                    let edge = max(image.width, image.height)
                    if edge != self.loopEdge {
                        self.loopFrames.removeAll()
                        self.loopEdge = edge
                    }
                    let picture = UIImage(cgImage: image)
                    if self.loopFrames.count < self.loopCapacity(picture) { self.loopFrames[slot] = picture }
                    if show && self.isPlaying && !self.displaysOriginal {
                        self.playback.frame = picture
                        self.shownSlot = slot
                    }
                }
            }
        }
    }

    private func renderNow() {
        renderInFlight = true
        dirty = false
        shownSlot = -1
        let engine = self.engine
        let at = time
        let original = displaysOriginal
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = original ? engine.originalFrame(quality: .preview) : engine.previewFrame(time: at)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let image { self.playback.frame = UIImage(cgImage: image) }
                    self.renderInFlight = false
                }
            }
        }
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        do {
            try store.save(project)
            saveFailed = store.photoWriteFailed(project.id)
        } catch {
            saveFailed = true
        }
    }

    /// Saves everything and the gallery thumbnail. Called when the editor closes.
    func flush() {
        saveTask?.cancel()
        stopPreview()
        saveNow()
        purgeUnusedAudio()
        let snapshot = engine
        let id = project.id
        let store = self.store
        DispatchQueue.global(qos: .utility).async {
            if let thumbnail = snapshot.renderFrame(time: 0, quality: RenderQuality(longEdge: 480)) {
                store.saveThumbnail(thumbnail, for: id)
            }
            // Home does not need the decoded cinemagraph frames this render may have loaded.
            VideoStoreCache.shared.clear()
        }
    }

    // MARK: Export

    /// Builds the closure the export screen uses to make files from the project as it is now.
    func makeExportRenderer() -> ExportCoordinator.Renderer {
        return { [weak self] choice, progress in
            guard let self else { throw ExportFailure.unavailable }
            let exporter = Exporter(project: self.project, assets: self.assets)
            let duration = self.project.loop.clampedDuration
            return try await withTaskCancellationHandler {
                switch choice.format {
                case .h264, .hevc:
                    let url = try await exporter.exportMP4(codec: choice.format == .hevc ? .hevc : .h264, size: choice.resolution, progress: progress)
                    return ExportItem(url: url, kind: .video)
                case .gif:
                    let url = try await exporter.exportGIF(options: choice.gif.clamped, progress: progress)
                    return ExportItem(url: url, kind: .gif)
                case .still:
                    let url = try await exporter.exportStill(format: choice.still, time: choice.stillPosition * duration, longEdge: nil)
                    return ExportItem(url: url, kind: .still)
                }
            } onCancel: {
                exporter.cancel()
            }
        }
    }

    /// A heads-up before exports that take a while: big pictures, high frame rates and long loops.
    func exportWarning(for choice: ExportChoice) -> String? {
        let seconds = project.loop.clampedDuration
        var reasons: [String] = []
        switch choice.format {
        case .h264, .hevc:
            if choice.resolution == .k4 { reasons.append("4K size") } else if choice.resolution == .k2 { reasons.append("2K size") }
            if project.loop.fps >= 60 { reasons.append("60 frames per second") }
            if seconds > 10 { reasons.append("a loop of \(Int(seconds.rounded())) seconds") }
        case .gif:
            if seconds * Double(choice.gif.clamped.fps) > 300 { reasons.append("a long GIF") }
        case .still:
            break
        }
        let capped = cappedGIFWarning(for: choice)
        guard !reasons.isEmpty else { return capped }
        let slow = "This export is large (\(reasons.joined(separator: ", "))). It can take several minutes. Keep Lumotion open and the screen on until it finishes."
        return capped.map { $0 + " " + slow } ?? slow
    }

    /// The video sizes the engine says this project can honestly fill, for the codec chosen.
    func availableResolutions(codec: VideoCodec) -> [ExportResolution] {
        Exporter(project: project, assets: assets).availableResolutions(codec: codec)
    }

    func exportEstimate(for choice: ExportChoice) -> String? {
        let exporter = Exporter(project: project, assets: assets)
        let estimate: ExportEstimate
        switch choice.format {
        case .h264, .hevc: estimate = exporter.estimateMP4(codec: choice.format == .hevc ? .hevc : .h264, size: choice.resolution)
        case .gif: estimate = exporter.estimateGIF(options: choice.gif.clamped)
        case .still: return nil
        }
        guard estimate.bytes > 0 else { return nil }
        var text = "About \(LMFormat.bytes(Int(estimate.bytes)))"
        if estimate.width > 0 { text += ", \(estimate.width) by \(estimate.height) pixels" }
        if estimate.frameCount > 0 { text += ", \(estimate.frameCount) frames" }
        text += "."
        return text
    }

    /// Set when a GIF has to use fewer frames per second than asked for, so the size stays within memory.
    private func cappedGIFWarning(for choice: ExportChoice) -> String? {
        guard choice.format == .gif else { return nil }
        let estimate = Exporter(project: project, assets: assets).estimateGIF(options: choice.gif.clamped)
        return estimate.isCapped ? estimate.warning : nil
    }
}

/// Tells one engine to free its caches whenever the system sends a memory warning.
private final class MemoryWarningObserver {
    private var token: NSObjectProtocol?

    init(engine: RenderEngine) {
        token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak engine] _ in
            engine?.handleMemoryWarning()
        }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}

/// Holds the display link weakly so the link does not keep the model alive.
private final class DisplayLinkProxy: NSObject {
    weak var model: EditorModel?

    init(_ model: EditorModel) { self.model = model }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            if let model { model.tick(link) }
        }
    }
}
