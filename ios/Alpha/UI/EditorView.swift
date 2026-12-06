import SwiftUI
import CoreImage

/// Review the last shot or edit a library photo: filters, strength, Alpha's crops, save a copy.
struct EditorView: View {
    let model: AppModel
    @State var session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @State private var base: CIImage?
    @State private var preview: UIImage?
    @State private var comparing = false
    @State private var asking = false
    @State private var saving = false
    @State private var status = ""
    @State private var renderToken = 0
    private let nums = ["①", "②", "③", "④"]

    init(model: AppModel, session: EditorSession) {
        self.model = model
        _session = State(initialValue: session)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44) }
                Spacer()
                Text(session.source == .library ? "Edit with Alpha" : "Alpha's edit").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Text("Hold to compare").font(.caption.weight(.semibold)).padding(.horizontal, 10).frame(height: 30)
                    .background(Capsule().fill(.white.opacity(0.12)))
                    .onLongPressGesture(minimumDuration: 0.05, pressing: { comparing = $0 }, perform: {})
            }
            .padding(.horizontal, 8)
            .foregroundStyle(.white)

            ZStack {
                if let p = preview {
                    Image(uiImage: p).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16))
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 6)

            if !session.why.isEmpty {
                Text(session.why).font(.footnote).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center).padding(.horizontal, 16)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button { ask() } label: {
                        HStack(spacing: 6) {
                            AlphaAvatar(size: 24)
                            Text(asking ? "Alpha is looking…" : session.plan == nil ? "Ask Alpha" : "Ask Alpha again").font(.footnote.weight(.semibold))
                        }
                        .padding(.leading, 6).padding(.trailing, 12).frame(height: 36)
                        .background(Capsule().fill(Color(red: 0.07, green: 0.19, blue: 0.24)))
                    }
                    .foregroundStyle(Color(red: 0.79, green: 0.96, blue: 1))
                    .disabled(asking)
                    Button { session.retouch.toggle(); status = ""; rerender() } label: {
                        Label("Retouch", systemImage: "wand.and.stars").font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).frame(height: 36)
                            .background(Capsule().fill(session.retouch ? Color.pink.opacity(0.3) : Color.white.opacity(0.08)))
                            .overlay(Capsule().stroke(session.retouch ? Color.pink : .clear, lineWidth: 1.5))
                    }
                    .foregroundStyle(.white)
                    toggleChip("AI light", icon: "sun.max", on: session.aiLight != nil, tint: .orange) {
                        session.aiLight = session.aiLight == nil ? 0.6 : nil
                    }
                    toggleChip("Night lift", icon: "moon", on: session.nightLift, tint: .yellow) { session.nightLift.toggle() }
                    if let plan = session.plan {
                        ForEach(Array(plan.options.enumerated()), id: \.element.id) { i, o in
                            frameChip("\(nums[min(i, 3)]) \(o.title)", crop: o.crop)
                        }
                        frameChip("Full photo", crop: .full)
                    }
                }
                .padding(.horizontal, 12)
            }

            FilterChips(selected: session.filterId) { id in
                session.filterId = id
                if id == "original" { session.amount = 1 }
                rerender()
            }
            HStack(spacing: 10) {
                Text("Strength").font(.caption).foregroundStyle(.secondary)
                Slider(value: $session.amount, in: 0...1) { editing in if !editing { rerender() } }.tint(.white)
                Text("\(Int(session.amount * 100))").font(.caption.monospacedDigit()).frame(width: 30, alignment: .trailing)
            }
            .padding(.horizontal, 16)

            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Text(session.source == .library ? "Close" : "Back").font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.14)))
                }
                Button { save() } label: {
                    Text(saving ? "Saving…" : status.isEmpty ? "Save a copy to Photos" : status).font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.white)).foregroundStyle(.black)
                }
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
                .disabled(saving)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .foregroundStyle(.white)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { load() }
        .onChange(of: comparing) { _, _ in rerender() }
    }

    private func toggleChip(_ label: String, icon: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button { action(); status = ""; rerender() } label: {
            Label(label, systemImage: icon).font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).frame(height: 36)
                .background(Capsule().fill(on ? tint.opacity(0.3) : Color.white.opacity(0.08)))
                .overlay(Capsule().stroke(on ? tint : .clear, lineWidth: 1.5))
        }
        .foregroundStyle(.white)
    }

    private func frameChip(_ label: String, crop: NRect) -> some View {
        let on = abs(session.crop.x - crop.x) + abs(session.crop.y - crop.y) + abs(session.crop.w - crop.w) < 0.01
        return Button(label) { session.crop = crop; status = ""; rerender() }
            .font(.footnote.weight(.semibold)).lineLimit(1).padding(.horizontal, 12).frame(height: 36)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(on ? Color.yellow : .clear, lineWidth: 1.5))
            .foregroundStyle(.white)
    }

    private func load() {
        let data = session.data
        DispatchQueue.global(qos: .userInitiated).async {
            guard var img = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return }
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            let s = min(1, 1600 / max(img.extent.width, img.extent.height))
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
            if let cg = FilterRenderer.shared.cgImage(img) {
                let small = CIImage(cgImage: cg)
                DispatchQueue.main.async {
                    base = small
                    rerender()
                    if session.source == .library && session.plan == nil { ask() }
                }
            }
        }
    }

    private func rerender() {
        guard let base else { return }
        renderToken += 1
        let token = renderToken
        let fid = comparing ? "original" : session.filterId
        let amt = session.amount
        let c = session.crop
        let retouch = session.retouch && !comparing
        let light = comparing ? nil : session.aiLight
        let lift = session.nightLift && !comparing
        DispatchQueue.global(qos: .userInitiated).async {
            var img = base
            if c != .full {
                let w = img.extent.width, h = img.extent.height
                let rect = CGRect(x: c.x * w, y: (1 - c.y - c.h) * h, width: c.w * w, height: c.h * h).integral
                img = img.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            }
            img = FilterRenderer.shared.enhance(img, aiLight: light, nightLift: lift, retouch: retouch).0
            let out = FilterRenderer.shared.apply(FilterLibrary.byId(fid), to: img, amount: amt, seed: 7)
            let ui = FilterRenderer.shared.cgImage(out).map { UIImage(cgImage: $0) }
            DispatchQueue.main.async { if token == renderToken { preview = ui } }
        }
    }

    private func ask() {
        guard let base, !asking else { return }
        asking = true
        Task { @MainActor in
            let analysisImage = base.transformed(by: CGAffineTransform(scaleX: 960 / max(base.extent.width, base.extent.height), y: 960 / max(base.extent.width, base.extent.height)))
            let jpegImage = base.transformed(by: CGAffineTransform(scaleX: 1024 / max(base.extent.width, base.extent.height), y: 1024 / max(base.extent.width, base.extent.height)))
            let cgA = FilterRenderer.shared.cgImage(analysisImage)
            let cgJ = FilterRenderer.shared.cgImage(jpegImage)
            let v = cgA.map { VisionEngine().analyse($0) } ?? VisionSnapshot()
            var plan: ShotPlan
            if let block = Spend.check() {
                plan = Planner.planOnDevice(v)
                plan.note = block == .noKey ? "Add your Claude key in Settings for Alpha's full edit." : "Monthly cap reached, so this is an on-device edit."
            } else if let cg = cgJ, let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.85) {
                var ctx = v.summary()
                if let l = v.person?.lines {
                    var fc: [String: Double] = [:]
                    for (c, z) in FramingEngine.feasible(l, currentZoom: 1, maxZoom: 3) { fc[c.rawValue] = z }
                    ctx["feasible_cuts"] = fc
                }
                do { plan = try await Planner.planWithClaude(jpeg: jpeg, context: ctx, photoMode: true) }
                catch { plan = Planner.planOnDevice(v); plan.note = "Couldn't reach Claude, so this is an on-device edit." }
            } else {
                plan = Planner.planOnDevice(v)
            }
            // Exact portrait crops from the pose, kept inside the photo (it can't be re-shot).
            Planner.resolve(&plan, person: v.person, zoom: 1, maxZoom: 3, lensStops: [])
            for i in plan.options.indices where plan.options[i].exact {
                var c = plan.options[i].box
                if c.h >= 1 { c = .full } else { c.x = min(1 - c.w, max(0, c.x)); c.y = min(1 - c.h, max(0, c.y)) }
                plan.options[i].box = c
            }
            session.plan = plan
            session.crop = plan.options[plan.best].crop
            session.filterId = plan.filterId
            session.amount = plan.filterStrength
            session.why = "\(FilterLibrary.byId(plan.filterId).name): \(plan.filterWhy)" + (plan.note.isEmpty ? "" : " (\(plan.note))")
            status = ""
            asking = false
            rerender()
        }
    }

    private func save() {
        saving = true
        let s = session
        DispatchQueue.global(qos: .userInitiated).async {
            let out = PhotoPipeline.process(data: s.data, filterId: s.filterId, amount: s.amount, crop: s.crop, retouch: s.retouch,
                                            nightLift: s.nightLift, aiLight: s.aiLight)
            DispatchQueue.main.async {
                Task { @MainActor in
                    do {
                        if let d = out.data { try await PhotoPipeline.save(edited: d, original: nil); status = "Saved ✓" }
                        else { status = "Couldn't render" }
                        if let t = out.thumb { model.lastThumb = t }
                        // remember this edit in the album
                        if let id = session.albumId, var item = AlbumStore.shared.items.first(where: { $0.id == id }) {
                            item.filterId = s.filterId; item.amount = s.amount; item.crop = s.crop; item.retouch = s.retouch; item.why = s.why
                            item.aiLight = s.aiLight; item.nightLift = s.nightLift
                            AlbumStore.shared.update(item, thumb: out.thumb)
                        } else {
                            let item = AlbumStore.shared.add(original: s.data, thumb: out.thumb, filterId: s.filterId, amount: s.amount,
                                                             crop: s.crop, why: s.why, retouch: s.retouch, source: s.source == .library ? "library" : "camera",
                                                             aiLight: s.aiLight, nightLift: s.nightLift)
                            session.albumId = item.id
                        }
                        model.albumVersion += 1
                    } catch {
                        status = "Allow Photos access"
                    }
                    saving = false
                }
            }
        }
    }
}
