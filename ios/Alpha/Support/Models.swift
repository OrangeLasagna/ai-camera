import Foundation
import CoreGraphics

/// Normalised rectangle: 0...1, origin top-left, in portrait frame coordinates.
struct NRect: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    var cx: Double { x + w / 2 }
    var cy: Double { y + h / 2 }
    static let full = NRect(x: 0, y: 0, w: 1, h: 1)

    func cg(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
    }

    /// A crop window of fraction k (same aspect as the frame) centred on (cx, cy), kept inside the frame.
    static func crop(cx: Double, cy: Double, k: Double) -> NRect {
        let kk = min(1, max(1.0 / 3.0, k))
        let x = min(1 - kk, max(0, cx - kk / 2))
        let y = min(1 - kk, max(0, cy - kk / 2))
        return NRect(x: x, y: y, w: kk, h: kk)
    }
}

enum SceneCategory: String, Codable, CaseIterable {
    case portrait, food, landscape, architecture, street, pet, interior, object, scene

    var label: String {
        switch self {
        case .portrait: return "Portrait"
        case .food: return "Food"
        case .landscape: return "Landscape"
        case .architecture: return "Architecture"
        case .street: return "Street"
        case .pet: return "Pet"
        case .interior: return "Interior"
        case .object: return "Object"
        case .scene: return "Scene"
        }
    }

    var subjectWord: String {
        switch self {
        case .portrait: return "the person"
        case .food: return "the food"
        case .landscape: return "the view"
        case .architecture: return "the building"
        case .street: return "the street scene"
        case .pet: return "your pet"
        case .interior: return "the room"
        case .object: return "the subject"
        case .scene: return "the scene"
        }
    }
}

enum Facing: String { case left, right, front }

enum BodyCut: String { case fullBody = "full_body", threeQuarter = "three_quarter", halfBody = "half_body", closeUp = "close_up", face }

/// Horizontal lines through the body (y, normalised top-left), from the pose skeleton.
/// Missing lower joints are estimated from body proportions so every portrait cut can be placed.
struct BodyLines {
    var top: Double          // top of the head (hair / hat)
    var eye: Double          // eye line
    var unit: Double         // eye-to-shoulder distance, the body's scale
    var shoulder: Double
    var hip: Double
    var knee: Double
    var ankle: Double
    var centerX: Double      // middle of face and torso
    var left: Double         // body extent
    var right: Double
    var kneeSeen = false
    var ankleSeen = false
}

struct PersonInfo {
    var box: NRect
    /// Head point (nose, else between the eyes) used as the composition anchor.
    var head: CGPoint?
    var cut: BodyCut
    var facing: Facing
    var distance: Double?
    var feet: Bool
    var lines: BodyLines? = nil
}

struct SceneStats {
    var luma = 0.5
    var contrast = 0.6
    var warmth = 0.0
    var sat = 0.3
    var green = 0.0
    var edgeDensity = 0.1
}

struct Subject {
    enum Kind { case person, object }
    var kind: Kind
    var box: NRect
    var label: String
    var head: CGPoint? = nil
    var chosen = false

    /// Where composition places the subject: the head for people, the centre for objects.
    var anchor: CGPoint { head ?? CGPoint(x: box.cx, y: box.cy) }
}

extension NRect {
    func contains(_ p: CGPoint, pad: Double = 0) -> Bool {
        p.x >= x - pad && p.x <= x + w + pad && p.y >= y - pad && p.y <= y + h + pad
    }
    func iou(_ o: NRect) -> Double {
        let ix = max(0, min(x + w, o.x + o.w) - max(x, o.x)), iy = max(0, min(y + h, o.y + o.h) - max(y, o.y))
        let inter = ix * iy
        let uni = w * h + o.w * o.h - inter
        return uni > 0 ? inter / uni : 0
    }
}

/// Everything the on-device vision pass knows about one frame.
struct VisionSnapshot {
    var person: PersonInfo?
    var persons: [PersonInfo] = []
    var people = 0
    var salient: NRect?
    var labels: [String] = []
    var horizonDegrees: Double?
    var stats = SceneStats()
    var category: SceneCategory = .scene
    var edges: [CGPoint] = []
    /// Average brightness of the main person's face (0...1), for backlight detection.
    var faceLuma: Double?

    var mainSubject: Subject? {
        if let p = person { return Subject(kind: .person, box: p.box, label: "person", head: p.head) }
        if let s = salient { return Subject(kind: .object, box: s, label: labels.first ?? "subject") }
        return nil
    }

    /// Compact context for Claude.
    func summary() -> [String: Any] {
        func r(_ b: NRect) -> [String: Double] {
            ["x": (b.x * 1000).rounded() / 1000, "y": (b.y * 1000).rounded() / 1000, "w": (b.w * 1000).rounded() / 1000, "h": (b.h * 1000).rounded() / 1000]
        }
        var d: [String: Any] = ["category": category.rawValue, "people": people, "scene_labels": Array(labels.prefix(6))]
        if let p = person {
            var pd: [String: Any] = ["box": r(p.box), "cut": p.cut.rawValue, "facing": p.facing.rawValue]
            if let dist = p.distance { pd["distance_m"] = (dist * 10).rounded() / 10 }
            d["person"] = pd
        }
        if let s = salient { d["salient_box"] = r(s) }
        d["light"] = ["brightness": (stats.luma * 100).rounded() / 100, "contrast": (stats.contrast * 100).rounded() / 100,
                      "warmth": (stats.warmth * 1000).rounded() / 1000, "saturation": (stats.sat * 100).rounded() / 100]
        return d
    }
}
