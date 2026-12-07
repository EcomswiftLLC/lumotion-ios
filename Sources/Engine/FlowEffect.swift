import Foundation
import CoreGraphics

/// A one-channel Float picture with a raw pointer for fast sampling in inner loops.
final class FloatField {
    let w: Int
    let h: Int
    let data: UnsafeMutablePointer<Float>

    init(width: Int, height: Int) {
        w = max(1, width)
        h = max(1, height)
        data = UnsafeMutablePointer<Float>.allocate(capacity: w * h)
        data.initialize(repeating: 0, count: w * h)
    }

    convenience init(mask: MaskBuffer) {
        self.init(width: mask.width, height: mask.height)
        for i in 0..<(w * h) { data[i] = Float(mask.data[i]) / 255 }
    }

    deinit { data.deallocate() }

    var byteCost: Int { w * h * 4 }

    /// Sample with canvas-normalised coordinates u, v in 0...1.
    @inline(__always)
    func sample(u: Float, v: Float) -> Float {
        bilinearField(data, w, h, u * Float(w) - 0.5, v * Float(h) - 0.5)
    }
}

/// Where one point falls in a field, worked out once and then used to read every field of that size.
struct FieldTap {
    private let i00: Int, i10: Int, i01: Int, i11: Int
    private let fx: Float, fy: Float

    @inline(__always)
    init(u: Float, v: Float, width w: Int, height h: Int) {
        let cx = min(max(u * Float(w) - 0.5, 0), Float(w - 1))
        let cy = min(max(v * Float(h) - 0.5, 0), Float(h - 1))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        fx = cx - Float(x0); fy = cy - Float(y0)
        i00 = y0 * w + x0; i10 = y0 * w + x1; i01 = y1 * w + x0; i11 = y1 * w + x1
    }

    @inline(__always)
    func read(_ f: UnsafeMutablePointer<Float>) -> Float {
        let top = f[i00] + (f[i10] - f[i00]) * fx
        let bottom = f[i01] + (f[i11] - f[i01]) * fx
        return top + (bottom - top) * fy
    }
}

/// A painted flow region baked into canvas space at working resolution: how much each pixel is affected, which way it
/// flows, and the fixed timing variation that keeps the movement from pulsing everywhere at once.
final class FlowField {
    let mask: FloatField
    let dx: FloatField
    let dy: FloatField
    /// Offset, in cycles, of each pixel's place in the flow cycle.
    let timing: FloatField
    /// Phase, in radians, of the small sideways ripple.
    let ripple: FloatField
    /// Normalised bounds (0...1) of the area where the mask is above a small threshold.
    let minU: Float
    let minV: Float
    let maxU: Float
    let maxV: Float
    let hasMotion: Bool

    init(mask: FloatField, dx: FloatField, dy: FloatField, timing: FloatField, ripple: FloatField,
         minU: Float, minV: Float, maxU: Float, maxV: Float, hasMotion: Bool) {
        self.mask = mask; self.dx = dx; self.dy = dy; self.timing = timing; self.ripple = ripple
        self.minU = minU; self.minV = minV; self.maxU = maxU; self.maxV = maxV
        self.hasMotion = hasMotion
    }

    var byteCost: Int { mask.byteCost * 5 }

    /// Bakes a region for a canvas of `canvasW` x `canvasH` pixels. Nil when nothing is painted. `hold` (canvas space,
    /// 0...1) marks what must stay still, for example people: the flow is taken out there.
    static func bake(region: FlowRegion, mapping: FrameMapping, sourceAspect: Double, canvasW: Int, canvasH: Int, hold: FloatField? = nil) -> FlowField? {
        let src = StrokeRaster.size(aspect: sourceAspect, longEdge: 768)
        guard let painted = StrokeRaster.paintMask(region.strokes, width: src.width, height: src.height,
                                                   featherBoost: min(max(region.softness, 0), 1) * 0.5) else { return nil }
        let long = 384
        let work = StrokeRaster.size(aspect: Double(canvasW) / Double(max(1, canvasH)), longEdge: long)
        let ww = work.width, wh = work.height
        let canvasMask = StrokeRaster.toCanvas(painted, mapping: mapping, width: ww, height: wh)
        let mask = FloatField(mask: canvasMask)
        let fdx = FloatField(width: ww, height: wh)
        let fdy = FloatField(width: ww, height: wh)
        let timing = FloatField(width: ww, height: wh)
        let ripple = FloatField(width: ww, height: wh)

        // Arrows in canvas pixel units.
        struct Seg { var ax: Float; var ay: Float; var bx: Float; var by: Float; var ux: Float; var uy: Float }
        var segs = [Seg]()
        let cw = Float(canvasW), ch = Float(canvasH)
        for arrow in region.arrows {
            let a = mapping.toCanvas(arrow.from)
            let b = mapping.toCanvas(arrow.to)
            let ax = Float(a.x) * cw, ay = Float(a.y) * ch, bx = Float(b.x) * cw, by = Float(b.y) * ch
            let len = ((bx - ax) * (bx - ax) + (by - ay) * (by - ay)).squareRoot()
            if len < 0.5 { continue }
            segs.append(Seg(ax: ax, ay: ay, bx: bx, by: by, ux: (bx - ax) / len, uy: (by - ay) / len))
        }
        let longSide = max(cw, ch)
        let eps = (0.06 * longSide) * (0.06 * longSide)
        var minU: Float = 1, minV: Float = 1, maxU: Float = 0, maxV: Float = 0
        for j in 0..<wh {
            let v = (Float(j) + 0.5) / Float(wh)
            for i in 0..<ww {
                let u = (Float(i) + 0.5) / Float(ww)
                let idx = j * ww + i
                if let hold { mask.data[idx] *= 1 - min(max(hold.sample(u: u, v: v), 0), 1) }
                if mask.data[idx] > 0.004 {
                    minU = min(minU, u); maxU = max(maxU, u); minV = min(minV, v); maxV = max(maxV, v)
                }
                if segs.isEmpty { continue }
                let px = u * cw, py = v * ch
                var sx: Float = 0, sy: Float = 0, sw: Float = 0
                for s in segs {
                    let abx = s.bx - s.ax, aby = s.by - s.ay
                    let len2 = abx * abx + aby * aby
                    let t = min(max(((px - s.ax) * abx + (py - s.ay) * aby) / len2, 0), 1)
                    let ex = px - (s.ax + abx * t), ey = py - (s.ay + aby * t)
                    let wgt = 1 / (ex * ex + ey * ey + eps)
                    sx += s.ux * wgt; sy += s.uy * wgt; sw += wgt
                }
                let ux = sx / sw, uy = sy / sw
                fdx.data[idx] = ux
                fdy.data[idx] = uy
                // The noise is stretched along the direction of travel, so water and cloud move in streaks, not blobs.
                let nx = px / longSide, ny = py / longSide
                let along = nx * ux + ny * uy
                let across = ny * ux - nx * uy
                timing.data[idx] = (valueNoise(along * 4, across * 11, 31) - 0.5) * 0.55
                ripple.data[idx] = 2 * Float.pi * (valueNoise(along * 9, across * 18, 53) + along * 3)
            }
        }
        if maxU < minU { return nil }
        return FlowField(mask: mask, dx: fdx, dy: fdy, timing: timing, ripple: ripple,
                         minU: minU, minV: minV, maxU: maxU, maxV: maxV, hasMotion: !segs.isEmpty)
    }
}

/// The two-phase flow warp. Every pixel samples the picture twice, a half cycle apart, and the two samples are
/// cross-faded with a triangle weight that is zero exactly when a sample jumps back to its start. After a whole number
/// of cycles every term repeats exactly, so the loop closes without a seam.
///
/// Three things keep it looking like moving water or cloud rather than a double exposure: the cross-fade keeps the
/// contrast of the texture around its local average, the movement eases out towards the edge of the painted area, and a
/// sample that would reach outside the area is pulled back, so rocks, shores and people are not dragged into the flow.
enum FlowApply {
    /// - Parameters:
    ///   - src: the untouched picture to sample from.
    ///   - mean: a small blurred copy of `src` (`GeometryStage.blurredSmall`), the local average colour.
    ///   - dst: receives the result; it already holds a copy of the picture (or earlier effects) and only masked pixels change.
    ///   - phase: loop phase 0...1.
    ///   - cycles: whole number of flow cycles per loop (at least 1).
    ///   - cycleScale: real cycles divided by `cycles`, so non-integer speeds still move at the right rate.
    static func apply(field: FlowField, region: FlowRegion, src: PixelBuffer, mean: PixelBuffer, dst: PixelBuffer, phase: Double, cycles: Int, cycleScale: Double) {
        guard field.hasMotion else { return }
        let w = dst.width, h = dst.height
        let s = Float(max(w, h))
        let amplitude = Float(min(max(region.strength, 0), 1)) * 0.08 * s * Float(cycleScale)
        if amplitude < 0.01 { return }
        let t = Float(phase) * Float(cycles)
        let theta = 2 * Float.pi * (t - t.rounded(.down))
        let x0 = max(0, Int((field.minU * Float(w)).rounded(.down)) - 2)
        let x1 = min(w - 1, Int((field.maxU * Float(w)).rounded(.up)) + 2)
        let y0 = max(0, Int((field.minV * Float(h)).rounded(.down)) - 2)
        let y1 = min(h - 1, Int((field.maxV * Float(h)).rounded(.up)) + 2)
        if x1 < x0 || y1 < y0 { return }
        let srcPtr = UnsafePointer<UInt8>(src.data)
        let meanPtr = UnsafePointer<UInt8>(mean.data)
        let mw = mean.width, mh = mean.height
        let meanX = Float(mw) / Float(w), meanY = Float(mh) / Float(h)
        let dstPtr = dst.data
        let mask = field.mask, fdx = field.dx, fdy = field.dy, timing = field.timing, ripple = field.ripple
        let invW = 1 / Float(w), invH = 1 / Float(h)
        parallelRows(y0, y1 + 1) { ra, rb in
            for y in ra..<rb {
                let fy = Float(y)
                let v = (fy + 0.5) * invH
                for x in x0...x1 {
                    let fx = Float(x)
                    let u = (fx + 0.5) * invW
                    let tap = FieldTap(u: u, v: v, width: mask.w, height: mask.h)
                    let m = tap.read(mask.data)
                    if m < 0.004 { continue }
                    let ddx = tap.read(fdx.data)
                    let ddy = tap.read(fdy.data)
                    var f0 = t + tap.read(timing.data)
                    f0 -= f0.rounded(.down)
                    let f1 = f0 >= 0.5 ? f0 - 0.5 : f0 + 0.5
                    let w0 = 1 - abs(1 - 2 * f0)
                    let w1 = 1 - w0
                    // The movement eases out towards the edge of the painted area.
                    let taper = smoothstep(0, 0.7, m)
                    let reach = amplitude * (0.2 + 0.8 * taper)
                    let side = amplitude * 0.05 * taper * sin(theta + tap.read(ripple.data))
                    let o0 = (f0 - 0.5) * reach
                    let o1 = (f1 - 0.5) * reach
                    var ax = -ddx * o0 - ddy * side, ay = -ddy * o0 + ddx * side
                    var bx = -ddx * o1 - ddy * side, by = -ddy * o1 + ddx * side
                    // Pull a sample back when it would come from outside the painted area.
                    let k0 = smoothstep(0.02, 0.3, mask.sample(u: u + ax * invW, v: v + ay * invH))
                    let k1 = smoothstep(0.02, 0.3, mask.sample(u: u + bx * invW, v: v + by * invH))
                    ax *= k0; ay *= k0; bx *= k1; by *= k1
                    let a = bilinear4(srcPtr, w, h, fx + ax, fy + ay)
                    let b = bilinear4(srcPtr, w, h, fx + bx, fy + by)
                    var out = a * w0 + b * w1
                    // Mixing two pictures flattens the texture; give back the contrast it lost.
                    let kept = (w0 * w0 + w1 * w1).squareRoot()
                    let gain = 1 + (1 / kept - 1) * taper * min(k0, k1)
                    if gain > 1.001 {
                        let average = bilinear4(meanPtr, mw, mh, (fx + 0.5) * meanX - 0.5, (fy + 0.5) * meanY - 0.5)
                        out = average + (out - average) * gain
                    }
                    let i = (y * w + x) * 4
                    let cover = min(1, m * 2)
                    if cover < 1 {
                        let under = load4(dstPtr, i)
                        out = under + (out - under) * cover
                    }
                    store4(dstPtr, i, out)
                }
            }
        }
    }
}
