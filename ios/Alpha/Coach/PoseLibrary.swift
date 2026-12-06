import SwiftUI

/// A pose suggestion for the person being photographed: a catalogue pose plus a tip for this scene.
struct PoseIdea: Equatable {
    var id: String
    var tip: String
    var pose: Pose { PoseLibrary.byId(id) }
}

struct Pose {
    enum Posture { case standing, sitting, any }
    enum Prop { case none, rail, cup, seat, table, wall, window, vsign, swirl, ground, fist, strap, gaze, back }
    let id: String
    let name: String
    let tip: String
    let posture: Posture
    /// Scene words (from Apple's scene labels) that make this pose a good fit.
    let tags: [String]
    let prop: Prop
    /// head, neck, left elbow, left hand, right elbow, right hand, pelvis, left knee, left foot, right knee, right foot
    /// (viewer's left/right) in a 1 × 1.2 box.
    let pts: [CGPoint]
}

enum PoseLibrary {
    private static func P(_ v: [Double]) -> [CGPoint] {
        stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
    }
    private static let legs: [Double] = [0.5, 0.62, 0.45, 0.88, 0.44, 1.12, 0.55, 0.88, 0.56, 1.12]

    static let all: [Pose] = [
        Pose(id: "lean_rail", name: "Lean on the rail", tip: "Rest an arm on the rail, look past the camera", posture: .standing,
             tags: ["rail", "fence", "balcony", "bridge", "pier", "railing"], prop: .rail,
             pts: P([0.55, 0.1, 0.52, 0.22, 0.38, 0.44, 0.42, 0.6, 0.78, 0.4, 0.95, 0.4, 0.5, 0.62, 0.46, 0.88, 0.42, 1.12, 0.56, 0.86, 0.52, 1.12])),
        Pose(id: "hands_face", name: "Hands to face", tip: "Cup both cheeks and look at the lens", posture: .any,
             tags: [], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.36, 0.44, 0.13, 0.62, 0.36, 0.56, 0.13] + legs)),
        Pose(id: "shade_sun", name: "Shade the sun", tip: "Hand over your brow, squint softly", posture: .standing,
             tags: ["sky", "sun", "sunset", "beach", "outdoor", "field"], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.42, 0.36, 0.6, 0.72, 0.14, 0.52, 0.05] + legs)),
        Pose(id: "look_away", name: "Look away, chin up", tip: "Turn your face to the light, chin slightly up", posture: .any,
             tags: [], prop: .gaze,
             pts: P([0.53, 0.09, 0.5, 0.22, 0.32, 0.45, 0.42, 0.58, 0.64, 0.42, 0.66, 0.6] + legs)),
        Pose(id: "hair_touch", name: "Touch your hair", tip: "Tuck your hair behind one ear", posture: .any,
             tags: [], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.42, 0.37, 0.6, 0.72, 0.2, 0.6, 0.07] + legs)),
        Pose(id: "walk_toward", name: "Walk toward me", tip: "Walk slowly toward the camera, look down then up", posture: .standing,
             tags: ["street", "road", "path", "alley", "sidewalk", "crosswalk"], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.4, 0.42, 0.55, 0.63, 0.43, 0.62, 0.62, 0.5, 0.62, 0.44, 0.86, 0.4, 1.1, 0.57, 0.9, 0.6, 1.14])),
        Pose(id: "look_back", name: "Look back", tip: "Walk away a step, then look back over your shoulder", posture: .standing,
             tags: ["street", "alley", "path", "corridor"], prop: .back,
             pts: P([0.45, 0.1, 0.5, 0.22, 0.38, 0.42, 0.37, 0.6, 0.62, 0.42, 0.63, 0.6] + legs)),
        Pose(id: "hold_cup", name: "Cup near your chin", tip: "Hold your drink with both hands near your chin", posture: .any,
             tags: ["coffee", "cup", "drink", "tea", "cafe", "beverage", "mug"], prop: .cup,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.42, 0.52, 0.32, 0.64, 0.4, 0.56, 0.26] + legs)),
        Pose(id: "sit_cross", name: "Sit, cross your legs", tip: "Cross your legs, hands resting on your knee", posture: .sitting,
             tags: ["bench", "chair", "stairs", "seat", "sofa"], prop: .seat,
             pts: P([0.5, 0.14, 0.5, 0.26, 0.42, 0.5, 0.62, 0.62, 0.58, 0.48, 0.66, 0.6, 0.5, 0.68, 0.68, 0.66, 0.66, 0.95, 0.66, 0.62, 0.8, 0.84])),
        Pose(id: "sit_lean", name: "Sit, lean on one hand", tip: "Lean back on one hand, legs stretched out", posture: .sitting,
             tags: ["grass", "bench", "beach", "stairs", "park"], prop: .seat,
             pts: P([0.47, 0.12, 0.48, 0.24, 0.36, 0.62, 0.3, 0.74, 0.62, 0.48, 0.62, 0.62, 0.5, 0.68, 0.66, 0.64, 0.86, 0.9, 0.68, 0.7, 0.9, 0.98])),
        Pose(id: "chin_rest", name: "Chin on hand", tip: "Elbow on the table, chin resting on your hand", posture: .sitting,
             tags: ["table", "desk", "cafe", "restaurant", "dining"], prop: .table,
             pts: P([0.5, 0.12, 0.5, 0.24, 0.36, 0.5, 0.5, 0.5, 0.6, 0.5, 0.53, 0.18, 0.5, 0.66, 0.62, 0.68, 0.6, 0.98, 0.6, 0.7, 0.58, 1.0])),
        Pose(id: "peace", name: "Peace sign", tip: "A peace sign beside your face, big smile", posture: .any,
             tags: [], prop: .vsign,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.42, 0.37, 0.6, 0.72, 0.3, 0.72, 0.12] + legs)),
        Pose(id: "cheek_poke", name: "Poke your cheek", tip: "One finger on your cheek, look at the lens", posture: .any,
             tags: [], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.36, 0.42, 0.36, 0.6, 0.64, 0.36, 0.56, 0.15] + legs)),
        Pose(id: "hands_pockets", name: "Hands in pockets", tip: "Hands in pockets, weight on one leg", posture: .standing,
             tags: ["street", "city", "building"], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.33, 0.42, 0.42, 0.6, 0.67, 0.42, 0.58, 0.6] + legs)),
        Pose(id: "arms_crossed", name: "Arms loosely crossed", tip: "Cross your arms loosely, relaxed smile", posture: .standing,
             tags: ["building", "office", "city"], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.36, 0.42, 0.6, 0.4, 0.64, 0.44, 0.4, 0.38] + legs)),
        Pose(id: "lean_wall", name: "Lean on the wall", tip: "Lean one shoulder on the wall, cross your ankles", posture: .standing,
             tags: ["wall", "brick", "graffiti", "door", "building"], prop: .wall,
             pts: P([0.44, 0.1, 0.45, 0.22, 0.33, 0.4, 0.31, 0.55, 0.6, 0.42, 0.6, 0.6, 0.5, 0.62, 0.52, 0.88, 0.6, 1.12, 0.56, 0.86, 0.5, 1.12])),
        Pose(id: "step_side", name: "Cross one leg", tip: "Cross one leg in front, hand on your hip", posture: .standing,
             tags: [], prop: .none,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.32, 0.45, 0.42, 0.58, 0.64, 0.42, 0.66, 0.6, 0.5, 0.62, 0.52, 0.88, 0.58, 1.12, 0.54, 0.88, 0.46, 1.12])),
        Pose(id: "spin", name: "Twirl", tip: "Spin slowly so your hair and skirt move", posture: .standing,
             tags: ["dress", "skirt", "field", "beach", "garden"], prop: .swirl,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.3, 0.32, 0.16, 0.3, 0.7, 0.32, 0.84, 0.3, 0.5, 0.62, 0.47, 0.88, 0.46, 1.12, 0.6, 0.84, 0.7, 1.0])),
        Pose(id: "squat", name: "Squat down", tip: "Squat low, elbows on your knees, look up", posture: .standing,
             tags: ["street", "stairs", "flower", "pet"], prop: .ground,
             pts: P([0.5, 0.38, 0.5, 0.5, 0.38, 0.74, 0.46, 0.66, 0.62, 0.74, 0.54, 0.62, 0.5, 0.85, 0.36, 0.78, 0.4, 1.1, 0.64, 0.78, 0.6, 1.1])),
        Pose(id: "hold_bag", name: "Hold your bag strap", tip: "Hold your bag strap, look off to the side", posture: .standing,
             tags: ["bag", "handbag", "shopping", "street"], prop: .strap,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.36, 0.42, 0.36, 0.6, 0.62, 0.36, 0.6, 0.24] + legs)),
        Pose(id: "jump", name: "Jump", tip: "Jump with arms up, I'll catch the top", posture: .standing,
             tags: ["beach", "field", "grass", "sky", "outdoor"], prop: .ground,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.36, 0.14, 0.3, 0.0, 0.64, 0.14, 0.7, 0.0, 0.5, 0.62, 0.42, 0.84, 0.34, 0.98, 0.58, 0.84, 0.66, 0.98])),
        Pose(id: "hug_self", name: "Hug your arms", tip: "Hug your arms gently, tilt your head", posture: .any,
             tags: ["cold", "snow", "winter", "coat"], prop: .none,
             pts: P([0.52, 0.1, 0.5, 0.22, 0.38, 0.44, 0.62, 0.3, 0.62, 0.46, 0.38, 0.3] + legs)),
        Pose(id: "window_gaze", name: "Gaze out the window", tip: "Hand on the glass, look out of the window", posture: .any,
             tags: ["window", "glass", "train", "curtain"], prop: .window,
             pts: P([0.55, 0.1, 0.52, 0.22, 0.38, 0.42, 0.38, 0.6, 0.74, 0.3, 0.85, 0.2] + legs)),
        Pose(id: "laugh", name: "Laugh, eyes closed", tip: "Laugh with your eyes closed, hand near your mouth", posture: .any,
             tags: [], prop: .none,
             pts: P([0.52, 0.1, 0.5, 0.22, 0.38, 0.38, 0.47, 0.15, 0.64, 0.42, 0.62, 0.58] + legs)),
        Pose(id: "reach_lens", name: "Reach toward the lens", tip: "Reach a fist toward the camera, playful face", posture: .any,
             tags: [], prop: .fist,
             pts: P([0.5, 0.1, 0.5, 0.22, 0.38, 0.42, 0.36, 0.6, 0.6, 0.34, 0.62, 0.3] + legs)),
    ]

    static let ids: [String] = all.map { $0.id }
    static func byId(_ id: String) -> Pose { all.first { $0.id == id } ?? all[1] }

    /// On-device choice when Claude isn't available: poses that fit the posture and what's in the scene.
    static func suggest(labels: [String], sitting: Bool, count: Int = 5) -> [PoseIdea] {
        let text = labels.joined(separator: " ").lowercased()
        let favourites: Set<String> = ["hands_face", "hair_touch", "look_away", "walk_toward", "peace", "laugh"]
        let scored = all.compactMap { p -> (Pose, Int)? in
            if sitting && p.posture == .standing { return nil }
            if !sitting && p.posture == .sitting { return nil }
            var s = p.tags.contains { text.contains($0) } ? 3 : 0
            if favourites.contains(p.id) { s += 1 }
            if p.id == "jump" || p.id == "squat" { s -= 1 }
            return (p, s)
        }
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, $0) })
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : order[$0.0.id]! < order[$1.0.id]! }
            .prefix(count).map { PoseIdea(id: $0.0.id, tip: $0.0.tip) }
    }
}

/// Stick-figure drawing of a pose.
struct PoseFigure: View {
    let pose: Pose
    var color: Color = .white
    var line: CGFloat = 2

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height / 1.2)
            let ox = (size.width - s) / 2, oy = (size.height - s * 1.2) / 2
            func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: ox + p.x * s, y: oy + p.y * s) }
            let q = pose.pts
            guard q.count == 11 else { return }
            let head = pt(q[0]), neck = pt(q[1]), pelvis = pt(q[6])
            let shL = CGPoint(x: neck.x - 0.12 * s, y: neck.y + 0.02 * s), shR = CGPoint(x: neck.x + 0.12 * s, y: neck.y + 0.02 * s)
            let hipL = CGPoint(x: pelvis.x - 0.07 * s, y: pelvis.y), hipR = CGPoint(x: pelvis.x + 0.07 * s, y: pelvis.y)
            var body = Path()
            body.move(to: neck); body.addLine(to: pelvis)
            body.move(to: shL); body.addLine(to: shR)
            body.move(to: shL); body.addLine(to: pt(q[2])); body.addLine(to: pt(q[3]))
            body.move(to: shR); body.addLine(to: pt(q[4])); body.addLine(to: pt(q[5]))
            body.move(to: hipL); body.addLine(to: hipR)
            body.move(to: hipL); body.addLine(to: pt(q[7])); body.addLine(to: pt(q[8]))
            body.move(to: hipR); body.addLine(to: pt(q[9])); body.addLine(to: pt(q[10]))
            let style = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
            ctx.stroke(body, with: .color(color), style: style)
            let r = 0.075 * s
            ctx.stroke(Path(ellipseIn: CGRect(x: head.x - r, y: head.y - r, width: 2 * r, height: 2 * r)), with: .color(color), style: style)
            // props, drawn fainter
            var prop = Path()
            let accent = color.opacity(0.55)
            switch pose.prop {
            case .rail: prop.move(to: pt(CGPoint(x: 0.7, y: 0.4))); prop.addLine(to: pt(CGPoint(x: 1.0, y: 0.4)))
            case .seat: prop.move(to: pt(CGPoint(x: 0.3, y: 0.72))); prop.addLine(to: pt(CGPoint(x: 0.95, y: 0.72)))
            case .table: prop.move(to: pt(CGPoint(x: 0.25, y: 0.52))); prop.addLine(to: pt(CGPoint(x: 0.85, y: 0.52)))
            case .wall: prop.move(to: pt(CGPoint(x: 0.27, y: 0.0))); prop.addLine(to: pt(CGPoint(x: 0.27, y: 1.15)))
            case .ground: prop.move(to: pt(CGPoint(x: 0.15, y: 1.16))); prop.addLine(to: pt(CGPoint(x: 0.85, y: 1.16)))
            case .window: prop.addRect(CGRect(origin: pt(CGPoint(x: 0.8, y: 0.05)), size: CGSize(width: 0.18 * s, height: 0.5 * s)))
            case .cup: let c = pt(q[5]); prop.addRect(CGRect(x: c.x - 0.03 * s, y: c.y - 0.02 * s, width: 0.06 * s, height: 0.08 * s))
            case .fist: let c = pt(q[5]); prop.addEllipse(in: CGRect(x: c.x - 0.07 * s, y: c.y - 0.07 * s, width: 0.14 * s, height: 0.14 * s))
            case .vsign: let c = pt(q[5])
                prop.move(to: c); prop.addLine(to: CGPoint(x: c.x - 0.03 * s, y: c.y - 0.07 * s))
                prop.move(to: c); prop.addLine(to: CGPoint(x: c.x + 0.03 * s, y: c.y - 0.07 * s))
            case .strap: prop.move(to: shR); prop.addLine(to: hipL)
            case .gaze: prop.move(to: CGPoint(x: head.x + r * 1.3, y: head.y)); prop.addLine(to: CGPoint(x: head.x + r * 3, y: head.y - r * 0.6))
            case .back: prop.move(to: CGPoint(x: head.x - r * 1.3, y: head.y)); prop.addLine(to: CGPoint(x: head.x - r * 3, y: head.y))
            case .swirl: prop.addArc(center: CGPoint(x: pelvis.x, y: pelvis.y + 0.1 * s), radius: 0.3 * s, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
            case .none: break
            }
            ctx.stroke(prop, with: .color(accent), style: StrokeStyle(lineWidth: line * 0.8, lineCap: .round))
        }
    }
}
