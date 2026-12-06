import Foundation
import CoreGraphics

/// Portrait cuts, named the way photographers (and Doka) name them.
enum PortraitCut: String, CaseIterable {
    case closeUp = "close_up"        // chest up
    case half = "half_body"          // to the waist
    case seven = "seven_tenths"      // to mid-thigh: outfit + face
    case nine = "nine_tenths"        // to mid-calf: lengthens the legs
    case full = "full_body"          // head to toe

    var name: String {
        switch self {
        case .closeUp: return "Close-up"
        case .half: return "Half body"
        case .seven: return "7/10 body"
        case .nine: return "9/10 body"
        case .full: return "Full body"
        }
    }

    /// Where the eye line sits from the top of the photo. Doka keeps the eyes on (or just under)
    /// the upper third line for most cuts, which leaves generous headroom.
    var eyeLine: Double {
        switch self {
        case .closeUp: return 0.36
        case .half: return 0.34
        case .seven: return 0.34
        case .nine: return 0.27
        case .full: return 0.19
        }
    }

    /// The bottom edge of the photo for this cut (never on a joint).
    func bottom(_ b: BodyLines) -> Double {
        let u = b.unit
        switch self {
        case .closeUp: return b.shoulder + 0.9 * u
        case .half: return b.hip - 0.15 * u
        case .seven: return b.hip + 0.5 * (b.knee - b.hip)
        case .nine: return b.knee + 0.5 * (b.ankle - b.knee)
        case .full: return b.ankle + 0.45 * u
        }
    }
}

enum Placement: String, CaseIterable {
    case left, center, right
    var x: Double { self == .left ? 0.37 : self == .right ? 0.63 : 0.5 }
    var name: String { self == .left ? "Left third" : self == .right ? "Right third" : "Centred" }
}

/// A composition: the crop (in the current view's coordinates) and where the subject's head should be.
struct Framing {
    var crop: NRect
    /// Head (anchor) minus crop centre. Translation-free: it only depends on the body's size,
    /// so it stays valid while the phone turns.
    var offset: CGPoint
    var h: Double { crop.h }
}

enum FramingEngine {
    /// Exact crop for a portrait cut and placement, from the pose lines. `zoom` is the current display
    /// zoom; the result is limited to what the camera can do (and the framing style's zoom cap).
    static func portrait(_ b: BodyLines, head: CGPoint, cut: PortraitCut, place: Placement,
                         zoom: Double, maxZoom: Double, lensStops: [Double]) -> Framing {
        let bottom = cut.bottom(b)
        let e = cut.eyeLine
        var h = (bottom - b.eye) / (1 - e)
        // The head must fit with room above it, whatever the eye-line rule says.
        h = max(h, (bottom - b.top) / 0.9)
        // Zoom limits: never wider than 1× (h ≤ zoom), never tighter than the cap.
        var z = zoom / max(0.05, h)
        z = min(maxZoom, max(1, z))
        for stop in lensStops where stop >= 1 && abs(z - stop) / stop < 0.12 { z = stop; break }
        h = zoom / z
        let y0 = b.eye - e * h
        var x0 = (0.5 * b.centerX + 0.5 * Double(head.x)) - place.x * h
        // Keep the whole body inside with a small margin (only if it fits at all).
        let m = 0.03 * h
        if b.right - b.left < h - 2 * m {
            if b.left < x0 + m { x0 = b.left - m }
            if b.right > x0 + h - m { x0 = b.right + m - h }
        }
        let crop = NRect(x: x0, y: y0, w: h, h: h)
        return Framing(crop: crop, offset: CGPoint(x: Double(head.x) - crop.cx, y: Double(head.y) - crop.cy))
    }

    /// Zoom a cut needs from 1×, or nil if it can't be done from here (needs a wider lens than 1×).
    static func zoomNeeded(_ b: BodyLines, cut: PortraitCut, currentZoom: Double) -> Double? {
        let bottom = cut.bottom(b)
        var h = (bottom - b.eye) / (1 - cut.eyeLine)
        h = max(h, (bottom - b.top) / 0.9)
        let z = currentZoom / max(0.05, h)
        guard z >= 0.95 else { return nil }
        // Lower-body cuts need those joints actually seen (or close to the frame edge).
        switch cut {
        case .nine: if !b.kneeSeen { return nil }
        case .full: if !b.ankleSeen && b.ankle > 1.03 { return nil }
        default: break
        }
        return (max(1, z) * 10).rounded() / 10
    }

    /// Cuts that work from where the user stands, with their zoom.
    static func feasible(_ b: BodyLines, currentZoom: Double, maxZoom: Double) -> [(PortraitCut, Double)] {
        PortraitCut.allCases.compactMap { c in
            guard let z = zoomNeeded(b, cut: c, currentZoom: currentZoom) else { return nil }
            // Tighter than the cap still works (looser framing), but skip cuts that would be absurdly loose.
            if z > maxZoom * 1.6 { return nil }
            return (c, min(z, maxZoom))
        }
    }

    /// Framing for an object/scene option: the crop around Claude's box, with the anchor at the subject.
    static func object(crop: NRect, anchor: CGPoint) -> Framing {
        Framing(crop: crop, offset: CGPoint(x: Double(anchor.x) - crop.cx, y: Double(anchor.y) - crop.cy))
    }
}
