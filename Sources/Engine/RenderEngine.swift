import Foundation
import CoreGraphics
import QuartzCore
import UIKit

private struct Boxed<T> {
    var value: T?
}

private func combine(_ values: Int...) -> Int {
    var hasher = Hasher()
    for v in values { hasher.combine(v) }
    return hasher.finalize()
}

/// Turns a `Project` plus `SourceAssets` into frames. One code path serves the live preview, the exporter and the tests.
/// Thread safe: `update(project:)` may be called from the main thread while another thread renders; a render uses the
/// project that was current when it started. Rendering is CPU only and deterministic: the same project and time always
/// give the same pixels, and the frame at the end of the loop equals the frame at its start.
final class RenderEngine {
    private struct Digests {
        var canvas = 0
        var look = 0
        var anchors = 0
        var depth = 0
        var cinemaMask = 0
        var cinemaStill = 0
        var cinemaSegment = 0
        var flows: [Int] = []
        var brushes: [Int] = []
    }

    private struct Snapshot {
        let project: Project
        let assets: SourceAssets
        let version: Int
        let digests: Digests
    }

    private let lock = NSLock()
    private var snap: Snapshot
    private var version = 0
    private let memo = Memo(budgetBytes: RenderEngine.memoBudgetBytes)
    private var localStore: (key: String, store: VideoFrameStore)?
    private var memoryToken: NSObjectProtocol?
    private var adaptiveEdge = 720
    private var smoothedMs: Double = 0

    init(project: Project, assets: SourceAssets) {
        snap = RenderEngine.makeSnapshot(project, assets, version: 0)
    }

    private static func makeSnapshot(_ p: Project, _ a: SourceAssets, version: Int) -> Snapshot {
        var d = Digests()
        d.canvas = combine(digest(p.canvas), p.source.pixelWidth, p.source.pixelHeight, p.source.kind == .video ? 1 : 0)
        d.look = combine(digest(p.look.filter), digest(p.look.intensity), digest(p.look.adjust))
        d.anchors = digest(p.anchors)
        d.depth = combine(digest(p.parallax.depthSource), digest(p.parallax.depthStrokes), digest(p.parallax.invertDepth))
        d.flows = p.flowRegions.map { combine(digest($0.strokes), digest($0.arrows), digest($0.softness), p.holdSubject ? 1 : 0) }
        d.brushes = p.livingEffects.map { digest($0.brush) }
        d.cinemaMask = digest(p.cinemagraph.maskStrokes)
        d.cinemaStill = digest(p.cinemagraph.stillTime)
        d.cinemaSegment = combine(digest(p.cinemagraph.segmentStart), digest(p.cinemagraph.segmentLength))
        return Snapshot(project: p, assets: a, version: version, digests: d)
    }

    // MARK: Public state

    /// The project the engine is currently rendering.
    var project: Project {
        lock.lock(); defer { lock.unlock() }
        return snap.project
    }

    /// The assets the engine is currently using.
    var assets: SourceAssets {
        lock.lock(); defer { lock.unlock() }
        return snap.assets
    }

    /// Swaps in an edited project. Cheap: cached work is reused for everything that did not change.
    func update(project: Project) {
        lock.lock()
        snap = RenderEngine.makeSnapshot(project, snap.assets, version: version)
        lock.unlock()
    }

    /// Swaps in new assets, for example when the subject mask finishes computing in the background.
    func update(assets: SourceAssets) {
        lock.lock()
        version += 1
        snap = RenderEngine.makeSnapshot(snap.project, assets, version: version)
        lock.unlock()
        memo.removeAll()
    }

    /// Bytes the render cache may hold: 12 percent of the device memory, at most 700 MB and at least 128 MB.
    static var memoBudgetBytes: Int {
        let ram = Int(min(ProcessInfo.processInfo.physicalMemory, UInt64(Int.max / 4)))
        return min(700 * 1024 * 1024, max(128 * 1024 * 1024, ram / 100 * 12))
    }

    /// Frees cached pictures and masks.
    func clearCaches() { memo.removeAll() }

    /// Call from `UIApplication.didReceiveMemoryWarningNotification`. Drops every cache the engine owns: rendered pictures
    /// and masks, the text bitmaps, and the decoded cinemagraph frames (they are read again from the video when the next
    /// frame needs them). An export that is running keeps the frames it holds, so it finishes normally.
    func handleMemoryWarning() {
        dropRenderCaches()
        lock.lock()
        localStore = nil
        lock.unlock()
        VideoStoreCache.shared.clear()
    }

    /// Frees the rendered pictures, masks and text bitmaps, but not the decoded cinemagraph frames.
    func dropRenderCaches() {
        memo.removeAll()
        LayerRenderer.clearCache()
    }

    /// Makes the engine react to system memory warnings by itself, so nobody has to forward them. With
    /// `keepingVideoFrames` it only drops the render caches and keeps the decoded cinemagraph frames it is using (an
    /// export that is running needs them to finish); without it, it does everything `handleMemoryWarning` does. The
    /// observer is removed when the engine goes away. Calling it again replaces the earlier setting. The exporter's
    /// engines use this.
    func observeMemoryWarnings(keepingVideoFrames: Bool) {
        let token = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            if keepingVideoFrames { self.dropRenderCaches() } else { self.handleMemoryWarning() }
        }
        lock.lock()
        let old = memoryToken
        memoryToken = token
        lock.unlock()
        if let old { NotificationCenter.default.removeObserver(old) }
    }

    deinit {
        if let token = memoryToken { NotificationCenter.default.removeObserver(token) }
    }

    /// The longest canvas edge, in pixels, that an export can fill with real detail. Photos can go to 4096. For a
    /// cinemagraph the moving part comes from decoded frames of a fixed size (see `VideoFrameStore.plan`), so asking for
    /// more only makes it softer; the UI should not offer sizes above this (but never below 1280, the 720p size).
    var maxUsefulExportLongEdge: Int {
        let s = current()
        return RenderEngine.maxUsefulExportLongEdge(project: s.project, assets: s.assets)
    }

    /// See `maxUsefulExportLongEdge`.
    static func maxUsefulExportLongEdge(project: Project, assets: SourceAssets) -> Int {
        guard project.source.kind == .video, let url = assets.videoURL, let info = VideoFrameStore.cachedVideoInfo(url) else { return 4096 }
        let cine = project.cinemagraph
        let plan = VideoFrameStore.plan(videoSize: info.size, videoFPS: info.fps, videoDuration: info.duration, start: cine.segmentStart,
                                        length: cine.segmentLength, budgetBytes: VideoFrameStore.defaultBudgetBytes)
        let mapping = FrameMapping(project: project)
        let reference = RenderEngine.canvasSize(for: project, longEdge: 1000)
        // The store has `plan.width` pixels across the whole picture; the canvas shows `ax` of it (more than the picture with fit).
        let kx = Double(plan.width) * mapping.ax / Double(max(1, reference.width))
        let ky = Double(plan.height) * mapping.ay / Double(max(1, reference.height))
        let useful = Int((1000 * min(kx, ky)).rounded())
        return min(4096, max(1280, useful))
    }

    /// The long edge the adaptive preview currently renders at (360...720).
    var previewLongEdge: Int {
        lock.lock(); defer { lock.unlock() }
        return adaptiveEdge
    }

    private func current() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return snap
    }

    // MARK: Size

    /// Canvas size in pixels for a long edge, from the project's aspect ratio. Both sides are even numbers.
    func canvasSize(longEdge: Int) -> (width: Int, height: Int) {
        RenderEngine.canvasSize(for: project, longEdge: longEdge)
    }

    /// Canvas size in pixels for a project and a long edge. Both sides are even numbers.
    static func canvasSize(for project: Project, longEdge: Int) -> (width: Int, height: Int) {
        let ratio = project.canvas.aspect.ratio(sourceAspect: project.source.aspect)
        let long = Double(max(16, longEdge))
        var w: Double, h: Double
        if ratio >= 1 { w = long; h = long / ratio } else { h = long; w = long * ratio }
        w = max(2, (w / 2).rounded() * 2)
        h = max(2, (h / 2).rounded() * 2)
        return (Int(w), Int(h))
    }

    /// The depth source the engine will really use for parallax (it falls back to the gradient when, for example, no subject mask exists).
    var effectiveDepthSource: DepthSource {
        let s = current()
        return DepthBuilder.effectiveSource(s.project.parallax, subject: s.assets.subjectMask, embedded: s.assets.embeddedDepth)
    }

    // MARK: Public rendering

    /// Renders the frame at `time` seconds (any time; it wraps around the loop). Blocks, so call it off the main thread.
    /// Returns nil when cancelled through `token` or when no source picture is available.
    func renderFrame(time: Double, quality: RenderQuality = .preview, token: RenderToken? = nil) -> CGImage? {
        renderBuffer(time: time, quality: quality, token: token)?.makeCGImage()
    }

    /// Like `renderFrame`, but picks the resolution itself: it starts at `RenderQuality.preview` and steps down towards
    /// `RenderQuality.draft` when frames take too long to keep up with 30 fps, and back up when there is headroom.
    func previewFrame(time: Double, token: RenderToken? = nil) -> CGImage? {
        let edge = previewLongEdge
        let start = CACurrentMediaTime()
        let image = renderBuffer(time: time, quality: RenderQuality(longEdge: edge), token: token)?.makeCGImage()
        let ms = (CACurrentMediaTime() - start) * 1000
        // A frame that took over a second included reading the video; it says nothing about the speed of rendering.
        if image != nil && ms < 1000 {
            lock.lock()
            smoothedMs = smoothedMs == 0 ? ms : smoothedMs * 0.7 + ms * 0.3
            if smoothedMs > 38 && adaptiveEdge > 360 {
                adaptiveEdge = max(360, (Int(Double(adaptiveEdge) * 0.85) / 8) * 8)
                smoothedMs = 0
            } else if smoothedMs < 14 && adaptiveEdge < 720 {
                adaptiveEdge = min(720, (Int(Double(adaptiveEdge) * 1.15) / 8) * 8 + 8)
                smoothedMs = 0
            }
            lock.unlock()
        }
        return image
    }

    /// The canvas-framed source with no effects and no look, for the "compare with original" button.
    func originalFrame(quality: RenderQuality = .preview) -> CGImage? {
        let s = current()
        let size = RenderEngine.canvasSize(for: s.project, longEdge: quality.longEdge)
        let buffer: PixelBuffer? = s.project.source.kind == .video
            ? cinemaStill(s, size.width, size.height)
            : canvasBase(s, size.width, size.height)
        return buffer?.makeCGImage()
    }

    /// Async wrapper that renders on a background queue. Cancelling the calling task cancels the render.
    func renderFrameAsync(time: Double, quality: RenderQuality = .preview) async -> CGImage? {
        let token = RenderToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: self.renderFrame(time: time, quality: quality, token: token))
                }
            }
        } onCancel: {
            token.cancel()
        }
    }

    /// Builds the caches for a quality level (decoding the cinemagraph segment, masks, look) so the first preview frame is fast.
    func prepare(quality: RenderQuality = .preview, token: RenderToken? = nil) {
        _ = renderBuffer(time: 0, quality: quality, token: token)
    }

    // MARK: Components

    /// The photo to compose from: the working copy when it has enough detail for this size, else the full photo.
    private static func picture(_ s: Snapshot, _ w: Int, _ h: Int) -> CGImage? {
        guard let proxy = s.assets.proxy else { return s.assets.still }
        let mapping = FrameMapping(canvas: s.project.canvas, sourceAspect: s.project.source.aspect)
        let rect = CanvasCompose.photoRect(mapping: mapping, width: w, height: h)
        let enough = Double(max(proxy.width, proxy.height)) >= Double(max(rect.width, rect.height)) * 1.4
        return enough ? proxy : s.assets.still
    }

    private func canvasBase(_ s: Snapshot, _ w: Int, _ h: Int) -> PixelBuffer? {
        guard let still = RenderEngine.picture(s, w, h) else { return nil }
        let key = MemoKey(tag: "base", a: s.version, b: s.digests.canvas, w: w, h: h)
        let buffer: PixelBuffer = memo.get(key, cost: { $0.byteCount }) {
            CanvasCompose.compose(image: still, canvas: s.project.canvas, sourceAspect: s.project.source.aspect, width: w, height: h)
                ?? PixelBuffer(width: w, height: h)
        }
        return buffer
    }

    private func looked(_ s: Snapshot, base: PixelBuffer, _ w: Int, _ h: Int) -> PixelBuffer {
        if s.project.look.isNeutralForColor { return base }
        let key = MemoKey(tag: "look", a: s.version, b: combine(s.digests.canvas, s.digests.look), w: w, h: h)
        return memo.get(key, cost: { $0.byteCount }) { LookProcessor.apply(s.project.look, to: base) }
    }

    private func cinemaStill(_ s: Snapshot, _ w: Int, _ h: Int) -> PixelBuffer? {
        guard let url = s.assets.videoURL else { return nil }
        let key = MemoKey(tag: "cinestill", a: combine(s.version, s.digests.cinemaStill), b: s.digests.canvas, w: w, h: h)
        let buffer: PixelBuffer = memo.get(key, cost: { $0.byteCount }) {
            let maxPixel = min(3840, max(w, h) * 2)
            guard let image = VideoFrameStore.still(url: url, at: s.project.cinemagraph.stillTime, maxPixel: maxPixel) else {
                return PixelBuffer(width: w, height: h)
            }
            return CanvasCompose.compose(image: image, canvas: s.project.canvas, sourceAspect: s.project.source.aspect, width: w, height: h)
                ?? PixelBuffer(width: w, height: h)
        }
        return buffer
    }

    /// The decoded frames of the segment: one store per project, the same for every preview size and for exports. The
    /// decode runs outside the render cache's lock (see `VideoStoreCache`), so previews of other pictures are not held up.
    private func frameStore(_ s: Snapshot, token: RenderToken?) -> VideoFrameStore? {
        guard let url = s.assets.videoURL else { return nil }
        let cine = s.project.cinemagraph
        let budget = VideoFrameStore.defaultBudgetBytes
        let stillPart = cine.stabilize ? cine.stillTime : 0
        let key = "\(url.path)|\(cine.segmentStart)|\(cine.segmentLength)|\(cine.stabilize)|\(stillPart)|\(budget)"
        lock.lock()
        if let held = localStore, held.key == key { lock.unlock(); return held.store }
        lock.unlock()
        let store = VideoStoreCache.shared.store(for: key) {
            VideoFrameStore.extract(url: url, start: cine.segmentStart, length: cine.segmentLength, budgetBytes: budget,
                                    stabilize: cine.stabilize, stillTime: cine.stillTime, token: token)
        }
        if let store {
            lock.lock()
            localStore = (key, store)
            lock.unlock()
        }
        return store
    }

    private func cinemaMask(_ s: Snapshot, _ w: Int, _ h: Int) -> FloatField {
        let key = MemoKey(tag: "cinemask", a: s.digests.cinemaMask, b: s.digests.canvas, w: w, h: h)
        return memo.get(key, cost: { $0.byteCost }) {
            let mapping = FrameMapping(project: s.project)
            let src = StrokeRaster.size(aspect: s.project.source.aspect, longEdge: 768)
            let work = StrokeRaster.size(aspect: Double(w) / Double(max(1, h)), longEdge: 384)
            let strokes = s.project.cinemagraph.maskStrokes
            // Nothing painted yet: the whole picture plays.
            let painted = StrokeRaster.paintMask(strokes, width: src.width, height: src.height) ?? MaskBuffer(width: src.width, height: src.height, value: 255)
            return FloatField(mask: StrokeRaster.toCanvas(painted, mapping: mapping, width: work.width, height: work.height))
        }
    }

    private func flowField(_ s: Snapshot, _ index: Int, _ w: Int, _ h: Int) -> FlowField? {
        let region = s.project.flowRegions[index]
        let key = MemoKey(tag: "flow", a: s.digests.flows[index], b: s.digests.canvas, w: w, h: h)
        let hold = s.project.holdSubject ? peopleField(s, w, h) : nil
        let box: Boxed<FlowField> = memo.get(key, cost: { $0.value?.byteCost ?? 16 }) {
            Boxed(value: FlowField.bake(region: region, mapping: FrameMapping(project: s.project), sourceAspect: s.project.source.aspect,
                                        canvasW: w, canvasH: h, hold: hold))
        }
        return box.value
    }

    /// People in canvas space, slightly widened so no movement touches their outline. Nil when none were found.
    private func peopleField(_ s: Snapshot, _ w: Int, _ h: Int) -> FloatField? {
        guard let people = s.assets.peopleMask else { return nil }
        let key = MemoKey(tag: "people", a: s.version, b: s.digests.canvas, w: w, h: h)
        let field: FloatField = memo.get(key, cost: { $0.byteCost }) {
            let work = StrokeRaster.size(aspect: Double(w) / Double(max(1, h)), longEdge: 384)
            let canvas = StrokeRaster.toCanvas(people, mapping: FrameMapping(project: s.project), width: work.width, height: work.height)
            let out = FloatField(mask: StrokeRaster.blur(canvas, radius: max(1, work.width / 128), passes: 2))
            for i in 0..<(out.w * out.h) { out.data[i] = min(1, out.data[i] * 1.8) }
            return out
        }
        return field
    }

    /// The local average colour of the picture the flow reads from. For a photo it is the same in every frame.
    private func flowMean(_ s: Snapshot, base: PixelBuffer, _ w: Int, _ h: Int) -> PixelBuffer {
        if s.project.source.kind == .video { return GeometryStage.blurredSmall(base) }
        let key = MemoKey(tag: "mean", a: s.version, b: combine(s.digests.canvas, s.digests.look), w: w, h: h)
        return memo.get(key, cost: { $0.byteCount }) { GeometryStage.blurredSmall(base) }
    }

    private func strokeField(_ strokes: [BrushStroke], digest d: Int, _ s: Snapshot, tag: String, _ w: Int, _ h: Int) -> FloatField? {
        if strokes.isEmpty { return nil }
        let key = MemoKey(tag: tag, a: d, b: s.digests.canvas, w: w, h: h)
        let box: Boxed<FloatField> = memo.get(key, cost: { $0.value?.byteCost ?? 16 }) {
            let src = StrokeRaster.size(aspect: s.project.source.aspect, longEdge: 768)
            guard let painted = StrokeRaster.paintMask(strokes, width: src.width, height: src.height, featherBoost: 0.1) else { return Boxed(value: nil) }
            let work = StrokeRaster.size(aspect: Double(w) / Double(max(1, h)), longEdge: 384)
            let canvasMask = StrokeRaster.toCanvas(painted, mapping: FrameMapping(project: s.project), width: work.width, height: work.height)
            return Boxed(value: FloatField(mask: canvasMask))
        }
        return box.value
    }

    private func subjectField(_ s: Snapshot, _ w: Int, _ h: Int) -> FloatField? {
        guard let subject = s.assets.subjectMask else { return nil }
        let key = MemoKey(tag: "subject", a: s.version, b: s.digests.canvas, w: w, h: h)
        let field: FloatField = memo.get(key, cost: { $0.byteCost }) {
            let work = StrokeRaster.size(aspect: Double(w) / Double(max(1, h)), longEdge: 384)
            let canvas = StrokeRaster.toCanvas(subject, mapping: FrameMapping(project: s.project), width: work.width, height: work.height)
            return FloatField(mask: StrokeRaster.blur(canvas, radius: max(1, work.width / 96), passes: 1))
        }
        return field
    }

    private func depthField(_ s: Snapshot, _ w: Int, _ h: Int) -> FloatField {
        let key = MemoKey(tag: "depth", a: combine(s.version, s.digests.depth), b: s.digests.canvas, w: w, h: h)
        return memo.get(key, cost: { $0.byteCost }) {
            DepthBuilder.build(settings: s.project.parallax, subject: s.assets.subjectMask, embedded: s.assets.embeddedDepth,
                               mapping: FrameMapping(project: s.project), sourceAspect: s.project.source.aspect, canvasW: w, canvasH: h)
        }
    }

    // MARK: Timing helpers

    /// Whole cycles and the leftover scale for effects that move a fixed distance per cycle (flow).
    private static func flowCycles(speed: Double, loop: LoopSpec) -> (k: Int, scale: Double) {
        let real = max(0.02, min(max(speed, 0.1), 3)) * min(max(loop.speed, 0.25), 4) * 0.35 * loop.clampedDuration
        let k = max(1, Int(real.rounded(.down)))
        return (k, real / Double(k))
    }

    private static func livingHz(_ kind: LivingEffectKind) -> Double {
        switch kind {
        case .ripple: return 0.5
        case .waves: return 0.5
        case .windSway: return 0.4
        case .heatHaze: return 0.8
        case .shimmer: return 0.6
        case .pulse: return 0.35
        case .lightSweep: return 0.25
        case .glitch: return 0.3
        case .wobble: return 0.4
        case .wiggle: return 0.5
        case .swirl: return 0.25
        }
    }

    private static func livingCycles(_ e: LivingEffect, loop: LoopSpec) -> Int {
        let real = min(max(e.speed, 0.1), 3) * min(max(loop.speed, 0.25), 4) * livingHz(e.kind) * loop.clampedDuration
        return max(1, Int(real.rounded()))
    }

    // MARK: The frame

    /// The picture every effect starts from at `time`: the looked photo, or for a cinemagraph the frozen frame with the
    /// live part from the video laid over it.
    private func sourceFrame(_ s: Snapshot, time: Double, _ w: Int, _ h: Int, quality: RenderQuality, token: RenderToken?) -> PixelBuffer? {
        if s.project.source.kind == .still {
            guard let base = canvasBase(s, w, h) else { return nil }
            return looked(s, base: base, w, h)
        }
        guard let still = cinemaStill(s, w, h), let store = frameStore(s, token: token) else { return nil }
        let loop = s.project.loop
        let cine = s.project.cinemagraph
        var u = time / loop.clampedDuration
        u -= u.rounded(.down)
        if loop.reverse { u = 1 - u }
        let length = store.length
        var raw: PixelBuffer
        if loop.mode == .pingPong || cine.pingPong {
            let tri = 1 - abs(2 * u - 1)
            raw = store.frame(at: tri * length)
        } else {
            let fade = min(cine.crossfade, length * 0.5)
            let loopLength = max(0.1, length - fade)
            let t = u * loopLength
            raw = store.frame(at: t)
            if fade > 0 && t < fade {
                let a = Float(smoothstep(0, 1, Float(t / fade)))
                raw = VideoFrameStore.mix(store.frame(at: length - fade + t), raw, a)
            }
        }
        let live = CanvasCompose.resample(raw, mapping: FrameMapping(project: s.project), width: w, height: h)
        let composite = still.clone()
        PixelOps.blend(composite, with: live, mask: cinemaMask(s, w, h))
        if s.project.look.isNeutralForColor { return composite }
        return LookProcessor.apply(s.project.look, to: composite)
    }

    /// Renders one frame into a pixel buffer. Used by the preview, the exporter and the tests.
    func renderBuffer(time: Double, quality: RenderQuality, token: RenderToken?) -> PixelBuffer? {
        let s = current()
        let project = s.project
        let size = RenderEngine.canvasSize(for: project, longEdge: quality.longEdge)
        let w = size.width, h = size.height
        let loop = project.loop
        let p = loop.phase(at: time)
        func cancelled() -> Bool { token?.isCancelled == true }

        guard let base = sourceFrame(s, time: time, w, h, quality: quality, token: token) else { return nil }
        if cancelled() { return nil }
        let cur = base.clone()
        var scratch: PixelBuffer?

        // 1. Flow regions
        var mean: PixelBuffer?
        for (i, region) in project.flowRegions.enumerated() where region.enabled && region.isPainted && region.hasDirection {
            guard let field = flowField(s, i, w, h) else { continue }
            let c = RenderEngine.flowCycles(speed: region.speed, loop: loop)
            let average = mean ?? flowMean(s, base: base, w, h)
            mean = average
            FlowApply.apply(field: field, region: region, src: base, mean: average, dst: cur, phase: p, cycles: c.k, cycleScale: c.scale)
            if cancelled() { return nil }
        }

        // 2. Living effects
        for (i, effect) in project.livingEffects.enumerated() where effect.enabled && effect.strength > 0 {
            if scratch == nil { scratch = PixelBuffer(width: w, height: h) }
            guard let tmp = scratch else { break }
            tmp.copy(from: cur)
            let brush = strokeField(effect.brush, digest: s.digests.brushes[i], s, tag: "lbrush", w, h)
            LivingFX.apply(effect, brush: brush, src: tmp, dst: cur, phase: p, cycles: RenderEngine.livingCycles(effect, loop: loop))
            if cancelled() { return nil }
        }

        // 3. Anchors hold their original pixels
        if !project.anchors.isEmpty, let anchor = strokeField(project.anchors, digest: s.digests.anchors, s, tag: "anchor", w, h) {
            PixelOps.blend(cur, with: base, mask: anchor)
        }
        if project.holdSubject, let people = peopleField(s, w, h) {
            PixelOps.blend(cur, with: base, mask: people)
        }

        // 4. Camera and parallax
        let aspect = Double(max(w, h)) / Double(max(1, min(w, h)))
        let pose = CameraMath.pose(project.camera, phase: p, frameAspect: aspect)
        let parallaxOn = project.parallax.enabled
        let depth: FloatField? = parallaxOn ? depthField(s, w, h) : nil
        let map = GeometryMap(width: w, height: h, pose: pose, parallax: project.parallax, depth: depth, phase: p)
        var frame = cur
        if !map.isIdentity {
            frame = GeometryStage.render(cur, map: map, edge: parallaxOn ? project.parallax.edgeFill : .stretch)
        }
        if cancelled() { return nil }

        // 5. Overlays
        if project.overlays.contains(where: { $0.enabled && $0.intensity > 0 }) {
            let layers = OverlayRenderer.draw(overlays: project.overlays, loop: loop, phase: p, width: w, height: h)
            var holdout: FloatField?
            if layers.hasUnder, let subject = subjectField(s, w, h) {
                holdout = GeometryStage.warpField(subject, map: map, width: w, height: h)
            }
            if let l = layers.underNormal { PixelOps.over(frame, layer: l, holdout: holdout) }
            if let l = layers.underAdditive { PixelOps.add(frame, layer: l, holdout: holdout) }
            if let l = layers.overNormal { PixelOps.over(frame, layer: l, holdout: nil) }
            if let l = layers.overAdditive { PixelOps.add(frame, layer: l, holdout: nil) }
        }

        // 6. Text and stickers
        LayerRenderer.draw(texts: project.texts, stickers: project.stickers, loop: loop, time: time, into: frame)

        // 7. Grain and flicker
        PostFX.apply(look: project.look, buffer: frame, phase: p, loop: loop)
        return cancelled() ? nil : frame
    }
}
