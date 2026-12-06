import Foundation
import Vision
import CoreImage
import CoreGraphics

/// Apple Vision on live frames (portrait buffers) and on stills.
final class VisionEngine {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var frame = 0
    private var last = VisionSnapshot()
    private var history: [SceneCategory] = []
    private var smoothBox: NRect?
    private var smoothDist: Double?

    // MARK: live frames (call on one serial queue)

    func process(_ pb: CVPixelBuffer, longSideFOV: Double) -> VisionSnapshot {
        frame += 1
        var snap = last
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        let pose = VNDetectHumanBodyPoseRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        var requests: [VNRequest] = [pose, humans]
        let doSaliency = frame % 3 == 0
        let doSlow = frame % 8 == 1
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let classify = VNClassifyImageRequest()
        let horizon = VNDetectHorizonRequest()
        if doSaliency { requests.append(saliency) }
        if doSlow { requests.append(classify); requests.append(horizon) }
        try? handler.perform(requests)

        let people = Self.refine((pose.results ?? []).compactMap { Self.person(from: $0, longSideFOV: longSideFOV) }, humans.results ?? [])
        snap.people = people.count
        snap.persons = people
        if var best = people.max(by: { $0.box.w * $0.box.h < $1.box.w * $1.box.h }) {
            if let s = smoothBox {
                let a = 0.45
                best.box = NRect(x: s.x + (best.box.x - s.x) * a, y: s.y + (best.box.y - s.y) * a,
                                 w: s.w + (best.box.w - s.w) * a, h: s.h + (best.box.h - s.h) * a)
            }
            if let d = best.distance, let sd = smoothDist { best.distance = sd + (d - sd) * 0.3 }
            smoothBox = best.box
            smoothDist = best.distance
            snap.person = best
        } else {
            snap.person = nil
            smoothBox = nil
            smoothDist = nil
        }
        if doSaliency { snap.salient = Self.salientBox(saliency) }
        if doSlow {
            snap.labels = Self.labels(classify)
            if let h = horizon.results?.first { snap.horizonDegrees = Double(h.angle) * 180 / .pi } else { snap.horizonDegrees = nil }
            let img = CIImage(cvPixelBuffer: pb)
            if let s = stats(img) { snap.stats = s.0; snap.edges = s.1 }
            snap.faceLuma = snap.person.flatMap { faceLuma(img, $0) }
        } else if snap.person == nil {
            snap.faceLuma = nil
        }
        let raw = Self.category(snap)
        history.append(raw)
        if history.count > 12 { history.removeFirst() }
        snap.category = Self.vote(history, current: last.category)
        last = snap
        return snap
    }

    // MARK: stills

    func analyse(_ cg: CGImage) -> VisionSnapshot {
        var snap = VisionSnapshot()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        let pose = VNDetectHumanBodyPoseRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let classify = VNClassifyImageRequest()
        let horizon = VNDetectHorizonRequest()
        try? handler.perform([pose, humans, saliency, classify, horizon])
        let aspect = Double(cg.width) / Double(max(1, cg.height))
        let people = Self.refine((pose.results ?? []).compactMap { Self.person(from: $0, longSideFOV: 70, aspect: aspect) }, humans.results ?? [])
        snap.people = people.count
        snap.persons = people
        snap.person = people.max(by: { $0.box.w * $0.box.h < $1.box.w * $1.box.h })
        snap.salient = Self.salientBox(saliency)
        snap.labels = Self.labels(classify)
        if let h = horizon.results?.first { snap.horizonDegrees = Double(h.angle) * 180 / .pi }
        if let s = stats(CIImage(cgImage: cg)) { snap.stats = s.0; snap.edges = s.1 }
        snap.faceLuma = snap.person.flatMap { faceLuma(CIImage(cgImage: cg), $0) }
        snap.category = Self.category(snap)
        return snap
    }

    // MARK: helpers

    /// Joints sit inside the body (no hair, clothes or shoes), so widen each skeleton box with the
    /// full-body person rectangle that overlaps it.
    private static func refine(_ people: [PersonInfo], _ rects: [VNHumanObservation]) -> [PersonInfo] {
        let boxes = rects.map { r -> NRect in
            let b = r.boundingBox
            return NRect(x: b.minX, y: 1 - b.maxY, w: b.width, h: b.height)
        }
        return people.map { p in
            var q = p
            if let best = boxes.max(by: { p.box.iou($0) < p.box.iou($1) }), p.box.iou(best) > 0.25 {
                let x0 = min(p.box.x, best.x), y0 = min(p.box.y, best.y)
                let x1 = max(p.box.x + p.box.w, best.x + best.w), y1 = max(p.box.y + p.box.h, best.y + best.h)
                q.box = NRect(x: max(0, x0), y: max(0, y0), w: min(1, x1) - max(0, x0), h: min(1, y1) - max(0, y0))
                if var l = q.lines {
                    let top = Double(best.y)
                    if top < l.eye - 0.4 * l.unit && top > l.eye - 1.1 * l.unit { l.top = top }
                    l.left = min(l.left, Double(best.x)); l.right = max(l.right, Double(best.x + best.w))
                    q.lines = l
                }
            }
            return q
        }
    }

    private static func person(from obs: VNHumanBodyPoseObservation, longSideFOV: Double, aspect: Double = 0.75) -> PersonInfo? {
        guard let pts = try? obs.recognizedPoints(.all) else { return nil }
        func p(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let r = pts[j], r.confidence > 0.3 else { return nil }
            return CGPoint(x: r.location.x, y: 1 - r.location.y)
        }
        let vis = pts.values.filter { $0.confidence > 0.3 }.map { CGPoint(x: $0.location.x, y: 1 - $0.location.y) }
        guard vis.count >= 5, p(.nose) != nil || p(.neck) != nil else { return nil }
        var x0 = vis.map { $0.x }.min()!, x1 = vis.map { $0.x }.max()!
        var y0 = vis.map { $0.y }.min()!, y1 = vis.map { $0.y }.max()!
        let neck = p(.neck)
        if let n = p(.nose), let nk = neck { y0 = min(y0, n.y - 0.75 * max(0.02, nk.y - n.y)) }
        else if let n = p(.nose) { y0 = min(y0, n.y - 0.06) }
        let feet = p(.leftAnkle) != nil || p(.rightAnkle) != nil
        if feet { y1 += 0.015 }
        let pad = (x1 - x0) * 0.12 + 0.01
        x0 = max(0, x0 - pad); x1 = min(1, x1 + pad); y0 = max(0, y0); y1 = min(1, y1)
        let knees = p(.leftKnee) != nil || p(.rightKnee) != nil
        let hips = p(.leftHip) != nil || p(.rightHip) != nil || p(.root) != nil
        let shoulders = p(.leftShoulder) != nil && p(.rightShoulder) != nil
        let cut: BodyCut = feet ? .fullBody : knees ? .threeQuarter : hips ? .halfBody : shoulders ? .closeUp : .face

        var facing = Facing.front
        if let n = p(.nose), let ls = p(.leftShoulder), let rs = p(.rightShoulder) {
            let sw = abs(ls.x - rs.x) + 0.001
            let off = (n.x - (ls.x + rs.x) / 2) / sw
            if off > 0.18 { facing = .right } else if off < -0.18 { facing = .left }
        }

        // distance from torso length: frame height corresponds to the long-side FOV
        var dist: Double?
        let fh = 0.5 / tan(longSideFOV * .pi / 360)
        func len(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(Double(a.x - b.x) * aspect, Double(a.y - b.y)) }
        if let nk = neck, let root = p(.root) { dist = 0.5 * fh / max(0.01, len(nk, root)) }
        else if let le = p(.leftEye), let re = p(.rightEye) { dist = 0.063 * fh / max(0.004, len(le, re)) }

        // Head point: nose, else between the eyes or ears, else estimated above the neck.
        // (Falling straight back to the neck made the guide ring jump whenever the nose was missed.)
        func mid(_ a: CGPoint?, _ b: CGPoint?) -> CGPoint? {
            guard let a, let b else { return nil }
            return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        var head = p(.nose) ?? mid(p(.leftEye), p(.rightEye)) ?? mid(p(.leftEar), p(.rightEar))
        if head == nil, let nk = neck {
            var lift = 0.06
            if let ls = p(.leftShoulder), let rs = p(.rightShoulder) { lift = Double(abs(ls.x - rs.x)) * aspect * 0.6 }
            head = CGPoint(x: nk.x, y: max(0, nk.y - CGFloat(lift)))
        }
        // Body lines for exact portrait cuts (eye line, shoulders, hips, knees, ankles).
        var lines: BodyLines?
        let eyeP = mid(p(.leftEye), p(.rightEye)) ?? p(.nose).map { CGPoint(x: $0.x, y: $0.y - 0.01) }
        let shP = mid(p(.leftShoulder), p(.rightShoulder)) ?? neck
        if let e = eyeP, let sh = shP, sh.y > e.y + 0.01 {
            let eye = Double(e.y)
            let u = Double(sh.y - e.y)
            let hipP = mid(p(.leftHip), p(.rightHip)) ?? p(.root)
            let kneeP = mid(p(.leftKnee), p(.rightKnee)) ?? p(.leftKnee) ?? p(.rightKnee)
            let ankleP = mid(p(.leftAnkle), p(.rightAnkle)) ?? p(.leftAnkle) ?? p(.rightAnkle)
            let hip = hipP.map { Double($0.y) } ?? eye + 3.5 * u
            let knee = kneeP.map { Double($0.y) } ?? hip + 1.8 * u
            let ankle = ankleP.map { Double($0.y) } ?? knee + max(1.2 * u, (knee - hip) * 1.0)
            var cx = Double(e.x)
            if let hp = hipP { cx = (Double(e.x) + Double(sh.x) + Double(hp.x)) / 3 } else { cx = (Double(e.x) + Double(sh.x)) / 2 }
            lines = BodyLines(top: eye - 0.62 * u, eye: eye, unit: u, shoulder: Double(sh.y), hip: hip, knee: max(hip + 0.3 * u, knee),
                              ankle: max(knee + 0.3 * u, ankle), centerX: cx, left: Double(x0), right: Double(x1),
                              kneeSeen: kneeP != nil, ankleSeen: ankleP != nil)
        }
        return PersonInfo(box: NRect(x: x0, y: y0, w: x1 - x0, h: y1 - y0), head: head, cut: cut, facing: facing, distance: dist, feet: feet, lines: lines)
    }

    private static func salientBox(_ req: VNGenerateAttentionBasedSaliencyImageRequest) -> NRect? {
        guard let obs = req.results?.first, let objs = obs.salientObjects, !objs.isEmpty else { return nil }
        var u = objs[0].boundingBox
        for o in objs.dropFirst() where o.confidence > 0.3 { u = u.union(o.boundingBox) }
        return NRect(x: u.minX, y: 1 - u.maxY, w: u.width, h: u.height)
    }

    private static func labels(_ req: VNClassifyImageRequest) -> [String] {
        (req.results ?? []).filter { $0.confidence > 0.2 }.prefix(10).map { $0.identifier }
    }

    private static let groups: [(SceneCategory, [String])] = [
        (.food, ["food", "dessert", "drink", "beverage", "baked", "fruit", "vegetable", "meal", "coffee", "cake", "sushi", "noodle", "pizza", "sandwich", "salad", "soup", "bread", "burger", "rice", "dish", "tableware", "plate", "cup"]),
        (.pet, ["animal", "dog", "cat", "bird", "mammal", "pet", "canine", "feline", "puppy", "kitten"]),
        (.architecture, ["structure", "building", "architecture", "skyscraper", "bridge", "tower", "cathedral", "temple", "castle", "house", "church", "mosque"]),
        (.street, ["street", "road", "vehicle", "car", "crosswalk", "traffic", "bus", "city"]),
        (.landscape, ["sky", "mountain", "beach", "sea", "ocean", "lake", "landscape", "field", "forest", "sunset", "sunrise", "desert", "waterfall", "cloud", "shore", "hill", "grass", "nature", "outdoor"]),
        (.interior, ["interior", "room", "indoor", "furniture", "restaurant", "cafe", "kitchen", "office", "bedroom", "living"]),
    ]

    static func category(_ s: VisionSnapshot) -> SceneCategory {
        if let p = s.person, p.box.h > 0.16 || p.cut == .face { return .portrait }
        let joined = s.labels.joined(separator: " ").lowercased()
        for (cat, words) in groups where words.contains(where: { joined.contains($0) }) {
            if cat == .landscape && s.stats.edgeDensity > 0.16 { return .architecture }
            return cat
        }
        if s.person != nil { return .street }
        if s.stats.luma < 0.4 { return .interior }
        return s.salient != nil ? .object : .scene
    }

    private static func vote(_ h: [SceneCategory], current: SceneCategory) -> SceneCategory {
        var count: [SceneCategory: Int] = [:]
        for c in h { count[c, default: 0] += 1 }
        var best = current, n = count[current] ?? 0
        for (c, k) in count where k > n { best = c; n = k }
        return best
    }

    /// Light statistics and strong-edge points from a tiny 48×64 render.
    /// Average luminance of the face area (from the pose: around the eyes, one head wide).
    func faceLuma(_ img: CIImage, _ p: PersonInfo) -> Double? {
        guard let l = p.lines, let h = p.head else { return nil }
        let ext = img.extent
        let w = 1.3 * l.unit * ext.height / ext.width      // unit is in height fractions
        let hh = 1.5 * l.unit
        let x0 = max(0, Double(h.x) - w / 2), y0 = max(0, l.eye - 0.55 * hh)
        let x1 = min(1, Double(h.x) + w / 2), y1 = min(1, l.eye + 0.45 * hh)
        guard x1 - x0 > 0.01, y1 - y0 > 0.01 else { return nil }
        let r = CGRect(x: ext.minX + x0 * ext.width, y: ext.minY + (1 - y1) * ext.height, width: (x1 - x0) * ext.width, height: (y1 - y0) * ext.height)
        let avg = img.cropped(to: r).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: r)])
        var px = [UInt8](repeating: 0, count: 4)
        ciContext.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(origin: avg.extent.origin, size: CGSize(width: 1, height: 1)), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (0.2126 * Double(px[0]) + 0.7152 * Double(px[1]) + 0.0722 * Double(px[2])) / 255
    }

    private func stats(_ img: CIImage) -> (SceneStats, [CGPoint])? {
        let W = 48, H = 64
        let ext = img.extent
        let scaled = img.transformed(by: CGAffineTransform(scaleX: CGFloat(W) / ext.width, y: CGFloat(H) / ext.height))
            .transformed(by: CGAffineTransform(translationX: -ext.minX * CGFloat(W) / ext.width, y: -ext.minY * CGFloat(H) / ext.height))
        var buf = [UInt8](repeating: 0, count: W * H * 4)
        ciContext.render(scaled, toBitmap: &buf, rowBytes: W * 4, bounds: CGRect(x: 0, y: 0, width: W, height: H),
                         format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var lum = [Double](repeating: 0, count: W * H)
        var sl = 0.0, sw = 0.0, ss = 0.0, sg = 0.0
        var hist = [Int](repeating: 0, count: 64)
        for i in 0..<(W * H) {
            let r = Double(buf[i * 4]) / 255, g = Double(buf[i * 4 + 1]) / 255, b = Double(buf[i * 4 + 2]) / 255
            let L = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lum[i] = L; sl += L; sw += r - b; sg += g - (r + b) / 2
            ss += max(r, g, b) - min(r, g, b)
            hist[min(63, Int(L * 64))] += 1
        }
        let n = Double(W * H)
        func pct(_ q: Double) -> Double {
            var acc = 0
            for k in 0..<64 { acc += hist[k]; if Double(acc) >= q * n { return Double(k) / 63 } }
            return 1
        }
        var pts: [(Double, Int, Int)] = []
        var edgeSum = 0.0
        for y in 1..<(H - 1) {
            for x in 1..<(W - 1) {
                let i = y * W + x
                let m = abs(lum[i + 1] - lum[i - 1]) + abs(lum[i + W] - lum[i - W])
                edgeSum += m
                pts.append((m, x, y))
            }
        }
        pts.sort { $0.0 > $1.0 }
        let edges = pts.prefix(150).map { CGPoint(x: (Double($0.1) + Double.random(in: -0.5...0.5)) / Double(W),
                                                  y: (Double($0.2) + Double.random(in: -0.5...0.5)) / Double(H)) }
        var st = SceneStats()
        st.luma = sl / n; st.contrast = pct(0.95) - pct(0.05); st.warmth = sw / n; st.sat = ss / n; st.green = sg / n
        st.edgeDensity = edgeSum / n
        return (st, edges)
    }
}
