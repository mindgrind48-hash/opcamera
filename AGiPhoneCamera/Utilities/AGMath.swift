import Foundation
import CoreGraphics

public enum AGMath {
    @inlinable
    public static func clamp<T: Comparable>(_ value: T, min lower: T, max upper: T) -> T {
        Swift.max(lower, Swift.min(upper, value))
    }

    @inlinable
    public static func lerp(_ a: Double, _ b: Double, t: Double) -> Double {
        a + (b - a) * clamp(t, min: 0.0, max: 1.0)
    }

    @inlinable
    public static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        guard edge1 != edge0 else { return x < edge0 ? 0.0 : 1.0 }
        let t = clamp((x - edge0) / (edge1 - edge0), min: 0.0, max: 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Approximate linear RGB white-balance multiplier for a correlated colour temperature (Kelvin)
    /// relative to D65 (6500K), plus green/magenta tint offset in [-100, 100].
    public static func whiteBalanceRGBMultipliers(temperatureKelvin: Double, tint: Double) -> (r: Double, g: Double, b: Double) {
        let k = clamp(temperatureKelvin, min: 2000.0, max: 12000.0)
        let targetRGB = planckianRGB(kelvin: k)
        let refRGB = planckianRGB(kelvin: 6500.0)

        var r = refRGB.r / max(targetRGB.r, 0.001)
        var g = refRGB.g / max(targetRGB.g, 0.001)
        var b = refRGB.b / max(targetRGB.b, 0.001)

        // Normalize to green channel
        let tintFactor = clamp(tint, min: -100.0, max: 100.0) / 100.0
        g *= (1.0 - tintFactor * 0.22)
        let norm = max((r + g + b) / 3.0, 0.001)
        r /= norm
        g /= norm
        b /= norm
        return (clamp(r, min: 0.4, max: 2.6), clamp(g, min: 0.4, max: 2.6), clamp(b, min: 0.4, max: 2.6))
    }

    /// Tanner Helland approximation of Planckian locus RGB in [0, 1].
    public static func planckianRGB(kelvin: Double) -> (r: Double, g: Double, b: Double) {
        let temp = clamp(kelvin, min: 1000.0, max: 40000.0) / 100.0
        let r: Double
        let g: Double
        let b: Double

        if temp <= 66.0 {
            r = 255.0
            g = 99.4708025861 * log(max(temp, 1.0)) - 161.1195681661
            if temp <= 19.0 {
                b = 0.0
            } else {
                b = 138.5177312231 * log(temp - 10.0) - 305.0447927307
            }
        } else {
            r = 329.698727446 * pow(temp - 60.0, -0.1332047592)
            g = 288.1221695283 * pow(temp - 60.0, -0.0755148492)
            b = 255.0
        }

        return (
            clamp(r / 255.0, min: 0.0, max: 1.0),
            clamp(g / 255.0, min: 0.0, max: 1.0),
            clamp(b / 255.0, min: 0.0, max: 1.0)
        )
    }

    /// Formats a shutter duration in seconds into classic photographic notation (e.g. "1/125", "1/4", "0.8\"").
    public static func formatShutterDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "AUTO" }
        if seconds >= 0.4 {
            return String(format: "%.1f\"", seconds)
        }
        let denom = max(1, Int((1.0 / seconds).rounded()))
        return "1/\(denom)"
    }

    /// Formats exposure compensation bias (e.g. "+0.7", "-1.3", "0.0").
    public static func formatEV(_ ev: Double) -> String {
        if abs(ev) < 0.04 { return "0.0" }
        return String(format: "%+.1f", ev)
    }

    /// Formats focal length equivalent nicely (e.g., "24mm").
    public static func formatFocalLength(_ mm: Double) -> String {
        "\(Int(mm.rounded()))mm"
    }

    /// Generates symmetric EV bracket offsets around 0 for multi-frame HDR capture.
    public static func bracketEVOffsets(count: Int, spreadEV: Double) -> [Float] {
        let safeCount = max(3, count % 2 == 0 ? count + 1 : count)
        let half = safeCount / 2
        let clampedSpread = clamp(spreadEV, min: 0.5, max: 3.0)
        return (-half...half).map { idx in
            let step = clampedSpread / Double(half)
            return Float(Double(idx) * step)
        }
    }

    /// Trims symmetric EV bracket offsets around the center (`0 EV`) exposure so hardware
    /// limits never drop all `+EV` highlight or `-EV` shadow frames.
    public static func trimBracketOffsetsBalanced(_ offsets: [Float], maxCount: Int) -> [Float] {
        guard maxCount > 0, offsets.count > maxCount else { return offsets }
        let mid = offsets.count / 2
        if maxCount == 1 { return [offsets[mid]] }
        let start = clamp(mid - maxCount / 2, min: 0, max: offsets.count - maxCount)
        return Array(offsets[start..<(start + maxCount)])
    }

    /// Evaluates a monotonic cubic Hermite spline (Catmull-Rom clamped) across 5 normalized control points.
    public static func evaluateToneCurve(x: Double, points: [Double]) -> Double {
        guard points.count >= 2 else { return clamp(x, min: 0, max: 1) }
        let clampedX = clamp(x, min: 0.0, max: 1.0)
        let n = points.count - 1
        let scaled = clampedX * Double(n)
        let idx = min(Int(scaled), n - 1)
        let t = scaled - Double(idx)
        let p0 = points[max(0, idx - 1)]
        let p1 = points[idx]
        let p2 = points[idx + 1]
        let p3 = points[min(n, idx + 2)]

        let t2 = t * t
        let t3 = t2 * t
        let v = 0.5 * (
            (2.0 * p1) +
            (-p0 + p2) * t +
            (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 +
            (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
        )
        return clamp(v, min: 0.0, max: 1.0)
    }

    /// Computes a filmic ACES-inspired highlight roll-off curve preserving natural shoulder compression.
    public static func filmicShoulder(_ x: Double, shoulderStrength: Double) -> Double {
        let v = max(0.0, x)
        let s = clamp(shoulderStrength, min: 0.0, max: 1.0)
        if s < 0.001 { return clamp(v, min: 0.0, max: 1.0) }
        // Blend between linear clamp and ACES-like rational roll-off
        let a = 2.51
        let b = 0.03
        let c = 2.43
        let d = 0.59
        let e = 0.14
        let aces = clamp((v * (a * v + b)) / (v * (c * v + d) + e), min: 0.0, max: 1.0)
        return lerp(clamp(v, min: 0.0, max: 1.0), aces, t: s)
    }

    /// Computes a centered crop rectangle for a target width/height aspect ratio within image bounds.
    public static func aspectCropRect(for size: CGSize, aspectRatio: Double) -> CGRect {
        guard size.width > 0, size.height > 0, aspectRatio > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let current = Double(size.width / size.height)
        if abs(current - aspectRatio) < 0.001 {
            return CGRect(origin: .zero, size: size)
        }
        if current > aspectRatio {
            let newWidth = size.height * CGFloat(aspectRatio)
            let x = (size.width - newWidth) * 0.5
            return CGRect(x: x, y: 0, width: newWidth, height: size.height)
        } else {
            let newHeight = size.width / CGFloat(aspectRatio)
            let y = (size.height - newHeight) * 0.5
            return CGRect(x: 0, y: y, width: size.width, height: newHeight)
        }
    }

    /// Computes luminance (Rec.709 / sRGB coefficients) for linear or display-referred RGB.
    @inlinable
    public static func luminance(r: Double, g: Double, b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Computes the exact rendered frame rectangle of an image inside a container view
    /// under either `.fit` (letterboxed, no crop) or `.fill` (full-bleed, cropped).
    public static func imageDisplayRect(
        imageSize: CGSize,
        containerSize: CGSize,
        fitMode: IGPreviewFitMode
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scaleX = containerSize.width / imageSize.width
        let scaleY = containerSize.height / imageSize.height
        let scale = (fitMode == .fit) ? min(scaleX, scaleY) : max(scaleX, scaleY)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    /// Converts a UI tap point inside `containerSize` into normalized image coordinates (`0...1`),
    /// accounting accurately for `.fit` letterboxing and `.fill` cropping!
    /// Returns `nil` when a tap lands inside black letterbox bars in `.fit` mode.
    public static func normalizedImagePoint(
        fromViewTap tap: CGPoint,
        imageSize: CGSize,
        containerSize: CGSize,
        fitMode: IGPreviewFitMode
    ) -> CGPoint? {
        let rect = imageDisplayRect(imageSize: imageSize, containerSize: containerSize, fitMode: fitMode)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let nx = (tap.x - rect.minX) / rect.width
        let ny = (tap.y - rect.minY) / rect.height
        if fitMode == .fit && (nx < 0.0 || nx > 1.0 || ny < 0.0 || ny > 1.0) {
            return nil
        }
        return CGPoint(
            x: clamp(Double(nx), min: 0.0, max: 1.0),
            y: clamp(Double(ny), min: 0.0, max: 1.0)
        )
    }

    /// Inverse of `normalizedImagePoint`: maps a normalized image coordinate (`0...1`)
    /// back onto exact screen coordinates inside `containerSize` so focus reticles stay locked to the subject.
    public static func viewPoint(
        fromNormalizedImagePoint norm: CGPoint,
        imageSize: CGSize,
        containerSize: CGSize,
        fitMode: IGPreviewFitMode
    ) -> CGPoint {
        let rect = imageDisplayRect(imageSize: imageSize, containerSize: containerSize, fitMode: fitMode)
        return CGPoint(
            x: rect.minX + clamp(norm.x, min: 0.0, max: 1.0) * rect.width,
            y: rect.minY + clamp(norm.y, min: 0.0, max: 1.0) * rect.height
        )
    }

    /// Maps a UI tap point inside a *cropped* preview rectangle (when `aspectRatio` differs from sensor ratio)
    /// accurately back to uncropped normalized sensor image coordinates (`0...1`).
    /// Returns `nil` when tapping outside the active cropped frame in `.fit` mode.
    public static func cropAwareNormalizedImagePoint(
        fromViewTap tap: CGPoint,
        imageSize: CGSize,
        aspectRatio: Double?,
        containerSize: CGSize,
        fitMode: IGPreviewFitMode
    ) -> CGPoint? {
        guard let aspectRatio, aspectRatio > 0, imageSize.width > 0, imageSize.height > 0 else {
            return normalizedImagePoint(fromViewTap: tap, imageSize: imageSize, containerSize: containerSize, fitMode: fitMode)
        }
        let crop = aspectCropRect(for: imageSize, aspectRatio: aspectRatio)
        let displayRect = imageDisplayRect(imageSize: crop.size, containerSize: containerSize, fitMode: fitMode)
        guard displayRect.width > 0, displayRect.height > 0 else { return nil }
        let cx = (tap.x - displayRect.minX) / displayRect.width
        let cy = (tap.y - displayRect.minY) / displayRect.height
        if fitMode == .fit && (cx < 0.0 || cx > 1.0 || cy < 0.0 || cy > 1.0) {
            return nil
        }
        let clampedX = clamp(Double(cx), min: 0.0, max: 1.0)
        let clampedY = clamp(Double(cy), min: 0.0, max: 1.0)
        let imgX = (Double(crop.minX) + clampedX * Double(crop.width)) / Double(imageSize.width)
        let imgY = (Double(crop.minY) + clampedY * Double(crop.height)) / Double(imageSize.height)
        return CGPoint(x: clamp(imgX, min: 0.0, max: 1.0), y: clamp(imgY, min: 0.0, max: 1.0))
    }

    /// Inverse of `cropAwareNormalizedImagePoint` so focus/exposure reticles stay aligned on cropped previews.
    public static func cropAwareViewPoint(
        fromNormalizedImagePoint norm: CGPoint,
        imageSize: CGSize,
        aspectRatio: Double?,
        containerSize: CGSize,
        fitMode: IGPreviewFitMode
    ) -> CGPoint {
        guard let aspectRatio, aspectRatio > 0, imageSize.width > 0, imageSize.height > 0 else {
            return viewPoint(fromNormalizedImagePoint: norm, imageSize: imageSize, containerSize: containerSize, fitMode: fitMode)
        }
        let crop = aspectCropRect(for: imageSize, aspectRatio: aspectRatio)
        let displayRect = imageDisplayRect(imageSize: crop.size, containerSize: containerSize, fitMode: fitMode)
        let cx = (Double(norm.x) * Double(imageSize.width) - Double(crop.minX)) / max(Double(crop.width), 1.0)
        let cy = (Double(norm.y) * Double(imageSize.height) - Double(crop.minY)) / max(Double(crop.height), 1.0)
        return CGPoint(
            x: displayRect.minX + clamp(cx, min: 0.0, max: 1.0) * Double(displayRect.width),
            y: displayRect.minY + clamp(cy, min: 0.0, max: 1.0) * Double(displayRect.height)
        )
    }

    /// Maps a normalized UI viewfinder coordinate (`x, y` in `0...1`, top-left origin)
    /// into `AVCaptureDevice` normalized sensor coordinate space based on the *actual*
    /// `videoRotationAngle` from `AVCaptureDevice.RotationCoordinator` and mirroring state.
    ///
    /// - On iPhone 17 Pro Max's square Center Stage front sensor in portrait, `rotationAngle` is `0°` (NOT `90°`).
    /// - On rear cameras (and legacy rectangular front sensors) in portrait, `rotationAngle` is typically `90°`.
    public static func devicePointForViewPoint(
        _ viewPoint: CGPoint,
        rotationAngle: CGFloat,
        isMirrored: Bool
    ) -> CGPoint {
        var x = clamp(Double(viewPoint.x), min: 0.0, max: 1.0)
        let y = clamp(Double(viewPoint.y), min: 0.0, max: 1.0)

        if isMirrored {
            x = 1.0 - x
        }

        // Normalize angle to {0, 90, 180, 270}
        let snapped = (Int((rotationAngle / 90.0).rounded()) * 90 % 360 + 360) % 360
        switch snapped {
        case 0:
            // Sensor native orientation already matches view orientation (e.g. Center Stage square sensor in portrait)
            return CGPoint(x: x, y: y)
        case 90:
            // Sensor rotated 90° CW relative to portrait view
            return CGPoint(x: y, y: 1.0 - x)
        case 180:
            return CGPoint(x: 1.0 - x, y: 1.0 - y)
        case 270:
            return CGPoint(x: 1.0 - y, y: x)
        default:
            return CGPoint(x: x, y: y)
        }
    }

    /// Estimates skin-tone probability in [0, 1] using YCbCr bounds calibrated across diverse skin tones.
    public static func skinToneProbability(r: Double, g: Double, b: Double) -> Double {
        let rr = clamp(r, min: 0, max: 1) * 255.0
        let gg = clamp(g, min: 0, max: 1) * 255.0
        let bb = clamp(b, min: 0, max: 1) * 255.0

        let y  =  0.299 * rr + 0.587 * gg + 0.114 * bb
        let cb = 128.0 - 0.168736 * rr - 0.331264 * gg + 0.5 * bb
        let cr = 128.0 + 0.5 * rr - 0.418688 * gg - 0.081312 * bb

        guard y > 22.0 else { return 0.0 }
        let cbWeight = smoothstep(edge0: 70.0, edge1: 86.0, x: cb) * (1.0 - smoothstep(edge0: 122.0, edge1: 138.0, x: cb))
        let crWeight = smoothstep(edge0: 127.0, edge1: 139.0, x: cr) * (1.0 - smoothstep(edge0: 170.0, edge1: 186.0, x: cr))
        let lumWeight = smoothstep(edge0: 22.0, edge1: 55.0, x: y)
        return clamp(cbWeight * crWeight * lumWeight, min: 0.0, max: 1.0)
    }
}
