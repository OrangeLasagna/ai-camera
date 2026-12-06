import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import UniformTypeIdentifiers
import ImageIO
import simd
import Vision

/// Renders Alpha filters with Core Image: a colour LUT (the per-pixel maths, ported from the web shader)
/// plus glow, vignette and grain layers.
final class FilterRenderer {
    static let shared = FilterRenderer()

    let device: MTLDevice?
    let context: CIContext
    private var cubes: [String: Data] = [:]
    private let lock = NSLock()
    private let cubeSize = 33

    private init() {
        device = MTLCreateSystemDefaultDevice()
        if let d = device {
            context = CIContext(mtlDevice: d, options: [.cacheIntermediates: false])
        } else {
            context = CIContext()
        }
    }

    // MARK: colour transform (same maths as the web app's shader)

    private static func luma(_ c: SIMD3<Double>) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    static func transform(_ input: SIMD3<Double>, _ p: FilterParams) -> SIMD3<Double> {
        let m = p.mix
        var c = SIMD3<Double>(m[0] * input.x + m[1] * input.y + m[2] * input.z,
                              m[3] * input.x + m[4] * input.y + m[5] * input.z,
                              m[6] * input.x + m[7] * input.y + m[8] * input.z)
        c *= pow(2, p.exp)
        c.x *= 1 + p.temp * 0.12
        c.z *= 1 - p.temp * 0.12
        c.y *= 1 - p.tint * 0.07
        var L = luma(c)
        let shLift: Double = p.sh * 0.22 * (1 - smooth(0, 0.55, L))
        let hiCut: Double = p.hi * 0.22 * smooth(0.45, 1, L)
        c = c + SIMD3<Double>(repeating: shLift - hiCut)
        c = simd_clamp(c, SIMD3<Double>.zero, SIMD3<Double>.one)
        let three = SIMD3<Double>(repeating: 3)
        let twoC: SIMD3<Double> = c * 2.0
        let sc: SIMD3<Double> = c * c * (three - twoC)
        let curveDelta: SIMD3<Double> = (sc - c) * p.curve
        c = c + curveDelta
        let half = SIMD3<Double>(repeating: 0.5)
        c = (c - half) * p.con + half
        L = luma(c)
        let s: Double = max(c.x, c.y, c.z) - min(c.x, c.y, c.z)
        let k: Double = p.sat * (1 + p.vib * (1 - s))
        let lv = SIMD3<Double>(repeating: L)
        c = lv + (c - lv) * k
        L = min(1, max(0, luma(c)))
        let shW: Double = (1 - L) * (1 - L)
        let hiW: Double = L * L
        let shPart: SIMD3<Double> = p.shCol * shW
        let hiPart: SIMD3<Double> = p.hiCol * hiW
        c = c + (shPart + hiPart) * p.split
        let mono: Double = c.x * p.monoW.x + c.y * p.monoW.y + c.z * p.monoW.z
        let mv = SIMD3<Double>(repeating: mono)
        c = c + (mv - c) * p.mono
        let fadeV = SIMD3<Double>(repeating: p.fade)
        c = fadeV + c * (1 - p.fade * 1.15)
        return simd_clamp(c, SIMD3<Double>.zero, SIMD3<Double>.one)
    }

    private func cube(for f: AlphaFilter) -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let c = cubes[f.id] { return c }
        let n = cubeSize
        var data = [Float](repeating: 0, count: n * n * n * 4)
        let d = Double(n - 1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let c = FilterRenderer.transform(SIMD3(Double(r) / d, Double(g) / d, Double(b) / d), f.p)
                    let i = ((b * n + g) * n + r) * 4
                    data[i] = Float(c.x)
                    data[i + 1] = Float(c.y)
                    data[i + 2] = Float(c.z)
                    data[i + 3] = 1
                }
            }
        }
        let out = data.withUnsafeBufferPointer { Data(buffer: $0) }
        cubes[f.id] = out
        return out
    }

    // MARK: full filter

    func apply(_ f: AlphaFilter, to image: CIImage, amount: Double, seed: Double = 0) -> CIImage {
        guard f.id != "original", amount > 0.001 else { return image }
        let p = f.p
        let ext = image.extent
        let minDim = min(ext.width, ext.height)

        let cubeF = CIFilter.colorCubeWithColorSpace()
        cubeF.inputImage = image
        cubeF.cubeDimension = Float(cubeSize)
        cubeF.cubeData = cube(for: f)
        cubeF.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        var out = cubeF.outputImage ?? image

        if p.glow > 0.001 {
            let th = CGFloat(p.glowTh), s = 1 / (1 - th)
            let bright = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: s, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: s, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: s, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -th * s, y: -th * s, z: -th * s, w: 0),
            ]).applyingFilter("CIColorClamp")
            let blurred = bright.clampedToExtent().applyingGaussianBlur(sigma: Double(minDim) * 0.012).cropped(to: ext)
            let hal = CGFloat(p.hal), gl = CGFloat(p.glow)
            let tinted = blurred.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gl * (1 + 0.25 * hal), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gl * (1 - 0.45 * hal), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gl * (1 - 0.65 * hal), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ]).applyingFilter("CIColorClamp")
            out = tinted.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: out])
        }

        if p.vig > 0.001 {
            out = out.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: ext.midX, y: ext.midY),
                kCIInputRadiusKey: hypot(ext.width, ext.height) * 0.42,
                kCIInputIntensityKey: min(1, p.vig * 1.6),
                "inputFalloff": 0.7,
            ])
        }

        if p.grain > 0.001 || p.chroma > 0.001 {
            let scale = max(1, minDim / 1100)
            let off = CGFloat(seed.truncatingRemainder(dividingBy: 97)) * 37
            let noise = CIFilter.randomGenerator().outputImage!
                .transformed(by: CGAffineTransform(translationX: off, y: off))
                .samplingNearest()
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
                .cropped(to: ext)
            let g = CGFloat(p.grain * 0.7), ch = CGFloat(p.chroma * 0.7)
            let layer = noise.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g + ch, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: g, y: ch, z: 0, w: 0),
                "inputBVector": CIVector(x: g, y: 0, z: ch, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: -(g + ch) / 2, y: -(g + ch) / 2, z: -(g + ch) / 2, w: 0),
            ])
            out = layer.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: out])
        }

        out = out.cropped(to: ext)
        if amount < 0.999 {
            out = image.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: out, kCIInputTimeKey: amount])
        }
        return out.cropped(to: ext)
    }

    // MARK: light retouch

    /// Subtle skin smoothing and face brightening, masked to the faces Vision finds.
    /// Soft-edged person cut-out (white = person), or nil when there's no person.
    func personMask(_ image: CIImage) -> CIImage? {
        let ext = image.extent
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        guard let buf = req.results?.first?.pixelBuffer else { return nil }
        var mask = CIImage(cvPixelBuffer: buf)
        var px = [UInt8](repeating: 0, count: 4)
        let avg = mask.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: mask.extent)])
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(origin: avg.extent.origin, size: CGSize(width: 1, height: 1)), format: .RGBA8, colorSpace: nil)
        if px[0] < 6 { return nil }
        mask = mask.transformed(by: CGAffineTransform(scaleX: ext.width / mask.extent.width, y: ext.height / mask.extent.height))
            .transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
        // Feather the edge so there is no halo.
        return mask.clampedToExtent().applyingGaussianBlur(sigma: Double(ext.width) * 0.006).cropped(to: ext)
    }

    /// Night portraits: lift the person a little (face and body) and very gently soften the background,
    /// so they stand out like Doka's night shots without washing out the dark scene.
    func nightLift(_ image: CIImage) -> (CIImage, Bool) {
        let ext = image.extent
        guard let mask = personMask(image) else { return (image, false) }
        let lifted = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.28])
            .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": 0.25, "inputHighlightAmount": 1.0])
        let background = image.clampedToExtent().applyingGaussianBlur(sigma: Double(ext.width) * 0.0025).cropped(to: ext)
        return (lifted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: mask]).cropped(to: ext), true)
    }

    /// Daytime AI light for a face darker than the scene (backlight, shade): brighter shadows on the person
    /// only, softer skin with eyes, brows and lips kept sharp, texture kept. strength 0...1.
    func aiLight(_ image: CIImage, strength: Double) -> (CIImage, Bool) {
        let ext = image.extent
        let k = min(1, max(0, strength))
        guard k > 0.02 else { return (image, false) }
        var out = image
        var applied = false
        // 1. Brighter shadows on the person only.
        if let mask = personMask(image) {
            let lifted = image.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": 0.25 + 0.4 * k, "inputHighlightAmount": 1.0])
                .applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.1 + 0.25 * k])
            out = lifted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask]).cropped(to: ext)
            applied = true
        }
        // 2. Softer skin, keeping eyes, brows and lips sharp.
        let req = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        guard let faces = req.results, !faces.isEmpty else { return (out, applied) }
        let faceW = faces.map { $0.boundingBox.width * ext.width }.sorted()[faces.count / 2]
        let smooth = out.clampedToExtent().applyingGaussianBlur(sigma: Double(faceW) * 0.01).cropped(to: ext)
        let softened = out.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: smooth, kCIInputTimeKey: 0.2 + 0.2 * k])
        var mask: CIImage?
        func spot(_ c: CGPoint, _ r: CGFloat, inner: CGFloat, white: Bool) -> CIImage? {
            CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: c.x, y: c.y), "inputRadius0": r * inner, "inputRadius1": r,
                "inputColor0": white ? CIColor.white : CIColor.black,
                "inputColor1": white ? CIColor(red: 0, green: 0, blue: 0, alpha: 0) : CIColor(red: 0, green: 0, blue: 0, alpha: 0),
            ])?.outputImage?.cropped(to: ext)
        }
        for f in faces {
            let b = f.boundingBox
            let c = CGPoint(x: ext.minX + b.midX * ext.width, y: ext.minY + b.midY * ext.height)
            let r = max(b.width * ext.width, b.height * ext.height)
            guard var faceMask = spot(c, r * 0.8, inner: 0.5, white: true) else { continue }
            // Keep features sharp: black spots over eyes, brows and lips.
            if let lm = f.landmarks {
                let regions = [lm.leftEye, lm.rightEye, lm.leftEyebrow, lm.rightEyebrow, lm.outerLips].compactMap { $0 }
                for region in regions {
                    let pts = region.pointsInImage(imageSize: ext.size)
                    guard !pts.isEmpty else { continue }
                    let xs = pts.map { $0.x }, ys = pts.map { $0.y }
                    let cc = CGPoint(x: ext.minX + (xs.min()! + xs.max()!) / 2, y: ext.minY + (ys.min()! + ys.max()!) / 2)
                    let rr = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!) * 0.75 + r * 0.02
                    if let dot = spot(cc, rr, inner: 0.6, white: false) {
                        faceMask = dot.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: faceMask]).cropped(to: ext)
                    }
                }
            }
            mask = mask.map { faceMask.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]).cropped(to: ext) } ?? faceMask
        }
        guard let m = mask else { return (out, applied) }
        let black = CIImage(color: .black).cropped(to: ext)
        let solidMask = m.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: black]).cropped(to: ext)
        return (softened.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: solidMask]).cropped(to: ext), true)
    }

    /// AI light, night lift and retouch in one place (same order everywhere: camera, editor, previews).
    func enhance(_ image: CIImage, aiLight light: Double?, nightLift night: Bool, retouch: Bool) -> (CIImage, [String]) {
        var img = image
        var labels: [String] = []
        if let k = light {
            let r = aiLight(img, strength: k)
            img = r.0
            if r.1 { labels += ["Softer skin", "Brighter shadows", "Detail kept"] }
        }
        if night {
            let r = nightLift(img)
            img = r.0
            if r.1 { labels += ["Face lifted", "Background softened"] }
        }
        if retouch { img = self.retouch(img) }
        return (img, labels)
    }

    func retouch(_ image: CIImage) -> CIImage {
        let ext = image.extent
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        guard let faces = req.results, !faces.isEmpty else { return image }
        let widths = faces.map { $0.boundingBox.width * ext.width }.sorted()
        let faceW = widths[widths.count / 2]
        let smooth = image.clampedToExtent().applyingGaussianBlur(sigma: Double(faceW) * 0.012).cropped(to: ext)
        let softened = image.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: smooth, kCIInputTimeKey: 0.45])
        let lifted = softened.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.16])
            .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.08])
        var mask: CIImage?
        for f in faces {
            let b = f.boundingBox
            let w = b.width * ext.width, h = b.height * ext.height
            let c = CGPoint(x: ext.minX + b.midX * ext.width, y: ext.minY + b.midY * ext.height)
            let r = max(w, h)
            guard let g = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0), "inputRadius0": r * 0.42, "inputRadius1": r * 0.85,
                "inputColor0": CIColor.white, "inputColor1": CIColor.black,
            ])?.outputImage else { continue }
            let shaped = g.transformed(by: CGAffineTransform(scaleX: 1, y: 1.2).concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
                .cropped(to: ext)
            mask = mask.map { shaped.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? shaped
        }
        guard let m = mask else { return image }
        return lifted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: m]).cropped(to: ext)
    }

    // MARK: watermark

    func watermark(_ image: CIImage) -> CIImage {
        let ext = image.extent
        let size = max(14, ext.width * 0.026)
        let gen = CIFilter.textImageGenerator()
        gen.text = "SHOT ON  α  ALPHA"
        gen.fontName = "HelveticaNeue-Medium"
        gen.fontSize = Float(size)
        gen.scaleFactor = 1
        guard let text = gen.outputImage else { return image }
        let faded = text.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.85)])
        let t = faded.transformed(by: CGAffineTransform(translationX: ext.midX - text.extent.width / 2, y: ext.minY + size * 1.2))
        return t.composited(over: image).cropped(to: ext)
    }

    // MARK: encoding

    func encode(_ image: CIImage, metadata: [String: Any], heif: Bool) -> Data? {
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: cs) else { return nil }
        let data = NSMutableData()
        let type = (heif ? UTType.heic : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        var props = metadata
        props[kCGImagePropertyOrientation as String] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            props[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        props[kCGImagePropertyPixelWidth as String] = cg.width
        props[kCGImagePropertyPixelHeight as String] = cg.height
        props[kCGImageDestinationLossyCompressionQuality as String] = 0.92
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
