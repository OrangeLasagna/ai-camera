import SwiftUI

struct OverlayView: View {
    let model: AppModel

    var body: some View {
        if model.mode == .scan || (model.mode == .guide && model.guide?.phase == .zoomIn) {
            TimelineView(.animation) { tl in
                canvas(time: tl.date.timeIntervalSinceReferenceDate)
            }
        } else {
            canvas(time: 0)
        }
    }

    private func canvas(time: Double) -> some View {
        Canvas { ctx, size in
            let W = size.width, H = size.height
            let iris = GraphicsContext.Shading.linearGradient(Gradient(colors: [.cyan, .pink, .yellow]), startPoint: .zero, endPoint: CGPoint(x: W, y: H))

            if model.grid && model.mode != .scan {
                var p = Path()
                for f in [1.0 / 3.0, 2.0 / 3.0] {
                    p.move(to: CGPoint(x: W * f, y: 0)); p.addLine(to: CGPoint(x: W * f, y: H))
                    p.move(to: CGPoint(x: 0, y: H * f)); p.addLine(to: CGPoint(x: W, y: H * f))
                }
                ctx.stroke(p, with: .color(.white.opacity(0.28)), lineWidth: 1)
                if model.hasMotion && abs(model.pitch) < 35 {
                    let a = model.roll * .pi / 180, L = W * 0.16
                    var lv = Path()
                    lv.move(to: CGPoint(x: W / 2 - cos(a) * L, y: H / 2 - sin(a) * L))
                    lv.addLine(to: CGPoint(x: W / 2 + cos(a) * L, y: H / 2 + sin(a) * L))
                    ctx.stroke(lv, with: .color(abs(model.roll) < 1.2 ? .yellow : .white.opacity(0.85)), lineWidth: 2)
                }
            }

            switch model.mode {
            case .live, .distance:
                if let sub = model.coachSubject, model.mode == .distance || sub.chosen {
                    let r = sub.box.cg(in: size)
                    brackets(ctx, r, color: sub.chosen ? .cyan : .yellow)
                    pill(ctx, at: CGPoint(x: r.midX, y: max(14, r.minY - 14)), text: sub.chosen ? "Your subject" : "Subject", size: size,
                         bg: sub.chosen ? .cyan : .yellow)
                }
            case .scan:
                for (i, e) in model.scanEdges.enumerated() {
                    let ph = (sin(time * 3.8 + Double(i) * 1.7) + 1) / 2
                    if ph < 0.35 { continue }
                    let c = CGPoint(x: e.x * W, y: e.y * H)
                    let rad = 1.5 + ph * 1.6
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)),
                             with: .color(i % 3 == 0 ? Color.cyan.opacity(ph) : Color.white.opacity(ph)))
                }
            case .options:
                if let plan = model.plan, plan.options.indices.contains(plan.best) {
                    targetRect(ctx, plan.options[plan.best].crop.cg(in: size), size: size, shading: iris)
                }
            case .guide:
                guard let g = model.guide else { break }
                if g.phase == .show {
                    targetRect(ctx, g.crop.cg(in: size), size: size, shading: iris)
                } else if g.phase == .zoomIn && !g.regionMode {
                    // Rings met: the planned frame grows from where it sits to fill the screen as the lens zooms in.
                    let zc = Double(model.camera.displayZoom)
                    let hh = min(1.02, g.cropH * zc / max(0.1, g.baseZoom))
                    let r = CGRect(x: (0.5 - hh / 2) * W, y: (0.5 - hh / 2) * H, width: hh * W, height: hh * H)
                    if hh < 0.98 { targetRect(ctx, r, size: size, shading: iris) }
                    let ph = time.truncatingRemainder(dividingBy: 1)
                    for i in 0..<24 {
                        let fx = Double(i % 6) / 5, fy = Double(i / 6) / 3
                        let pt = CGPoint(x: r.minX + r.width * (0.2 + 0.6 * fx), y: r.minY + r.height * (0.25 + 0.5 * fy))
                        let a = (sin(ph * 6.28 + Double(i)) + 1) / 2
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 1.6, y: pt.y - 1.6, width: 3.2, height: 3.2)), with: .color(.white.opacity(0.25 + 0.5 * a)))
                    }
                } else if g.phase == .locked {
                    // nothing: the glowing border says it's locked
                } else if g.regionMode {
                    if let r = g.tracked, !g.zoomedIn {
                        let rr = r.cg(in: size)
                        ctx.stroke(Path(roundedRect: rr, cornerRadius: 12), with: iris, lineWidth: 2.5)
                        ring(ctx, CGPoint(x: rr.midX, y: rr.midY), radius: 24, shading: iris, width: 4)
                    }
                    crosshair(ctx, CGPoint(x: W / 2, y: H / 2), locked: model.locked)
                } else {
                    let target = CGPoint(x: g.target.x * W, y: g.target.y * H)
                    ring(ctx, target, radius: model.locked ? 30 : 26, shading: iris, width: 4)
                }
                let hint = model.tiltHint
                if !hint.isEmpty { pill(ctx, at: CGPoint(x: W / 2, y: H - 70), text: hint, size: size, bg: .black.opacity(0.6), fg: .white) }
            }
        }
    }

    private func brackets(_ ctx: GraphicsContext, _ r: CGRect, color: Color = .yellow) {
        let L = min(22, r.width / 3, r.height / 3)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + L)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + L, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - L, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + L))
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - L)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX - L, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + L, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY - L))
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
    }

    private func pill(_ ctx: GraphicsContext, at c: CGPoint, text: String, size: CGSize, bg: Color = .yellow, fg: Color = Color(red: 0.17, green: 0.13, blue: 0)) {
        let t = ctx.resolve(Text(text).font(.system(size: 12, weight: .bold)).foregroundStyle(fg))
        let ts = t.measure(in: size)
        let w = ts.width + 18, h: CGFloat = 22
        let x = min(size.width - w - 4, max(4, c.x - w / 2))
        let r = CGRect(x: x, y: c.y - h / 2, width: w, height: h)
        ctx.fill(Path(roundedRect: r, cornerRadius: h / 2), with: .color(bg))
        ctx.draw(t, at: CGPoint(x: r.midX, y: r.midY))
    }

    private func targetRect(_ ctx: GraphicsContext, _ r: CGRect, size: CGSize, shading: GraphicsContext.Shading) {
        var dim = Path(CGRect(origin: .zero, size: size))
        dim.addPath(Path(roundedRect: r, cornerRadius: 14))
        ctx.fill(dim, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))
        ctx.stroke(Path(roundedRect: r, cornerRadius: 14), with: shading, lineWidth: 3)
    }

    private func ring(_ ctx: GraphicsContext, _ c: CGPoint, radius: CGFloat, shading: GraphicsContext.Shading, width: CGFloat) {
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)), with: shading, lineWidth: width)
    }

    private func crosshair(_ ctx: GraphicsContext, _ c: CGPoint, locked: Bool) {
        let col: Color = locked ? .mint : .white
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 15, y: c.y - 15, width: 30, height: 30)), with: .color(col.opacity(0.9)), lineWidth: 2)
        var p = Path()
        p.move(to: CGPoint(x: c.x - 9, y: c.y)); p.addLine(to: CGPoint(x: c.x + 9, y: c.y))
        p.move(to: CGPoint(x: c.x, y: c.y - 9)); p.addLine(to: CGPoint(x: c.x, y: c.y + 9))
        ctx.stroke(p, with: .color(col), lineWidth: 2.5)
    }
}


/// The moving marker (your subject's head) and its guide line, animated so it glides instead of jumping.
struct GuideMarkers: View {
    let model: AppModel

    var body: some View {
        GeometryReader { geo in
            if model.mode == .guide, let g = model.guide, g.phase == .aim, !g.regionMode, let m = g.moving {
                let W = geo.size.width, H = geo.size.height
                let mv = CGPoint(x: min(W - 20, max(20, m.x * W)), y: min(H - 20, max(20, m.y * H)))
                let target = CGPoint(x: g.target.x * W, y: g.target.y * H)
                ZStack {
                    if !model.locked {
                        GuideLine(from: mv, to: target)
                            .stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 6]))
                    }
                    CrosshairMark(locked: model.locked).position(mv)
                }
                .animation(.linear(duration: 0.13), value: mv)
            }
        }
        .allowsHitTesting(false)
    }
}

struct GuideLine: Shape {
    var from: CGPoint
    var to: CGPoint
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(from.x, from.y), AnimatablePair(to.x, to.y)) }
        set { from = CGPoint(x: newValue.first.first, y: newValue.first.second); to = CGPoint(x: newValue.second.first, y: newValue.second.second) }
    }
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: from)
        p.addLine(to: to)
        return p
    }
}

struct CrosshairMark: View {
    let locked: Bool
    var body: some View {
        let col: Color = locked ? .mint : .white
        ZStack {
            Circle().stroke(col.opacity(0.9), lineWidth: 2).frame(width: 30, height: 30)
            Rectangle().fill(col).frame(width: 18, height: 2.5)
            Rectangle().fill(col).frame(width: 2.5, height: 18)
        }
        .shadow(color: .black.opacity(0.35), radius: 2)
    }
}
