import SwiftUI
import AVKit
import PhotosUI

struct CameraScreen: View {
    @Bindable var model: AppModel
    @State private var pickerItem: PhotosPickerItem?
    @State private var pinchStart: Double?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geo in
            let vfW = geo.size.width - 24
            let vfH = min(vfW * 4 / 3, geo.size.height - 210)
            let w = vfH * 3 / 4
            ZStack {
                Color.black.ignoresSafeArea()
                if model.denied {
                    DeniedView()
                } else {
                    VStack(spacing: 0) {
                        Spacer(minLength: 6).frame(maxHeight: 34)
                        viewfinder(width: w, height: vfH)
                        belowRow.frame(height: 60)
                        Spacer(minLength: 0)
                        controls.frame(height: 118)
                    }
                    .frame(width: geo.size.width)
                }
                if model.showStrip {
                    VStack { Spacer(); FilterPanel(model: model) }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.mode == .options, let plan = model.plan {
                    VStack { Spacer(); OptionsSheet(model: model, plan: plan) }
                        .transition(.move(edge: .bottom))
                }
                if let shot = model.shotPreview {
                    ShotPreviewView(image: shot, before: model.shotBefore, labels: model.shotLabels, note: model.shotNote)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .onTapGesture { model.shotPreview = nil; model.shotBefore = nil }
                }
            }
        }
        .statusBarHidden()
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
        .onChange(of: phase) { _, p in
            if p == .active { model.appBecameActive() } else if p == .background { model.appWentBackground() }
        }
        .onCameraCaptureEvent { event in
            if event.phase == .ended { model.shutter() }
        }
        .sheet(isPresented: $model.showSettings) { SettingsView(model: model) }
        .fullScreenCover(item: $model.editor) { s in EditorView(model: model, session: s) }
        .fullScreenCover(isPresented: $model.showAlbum) { AlbumView(model: model) }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self) { model.openLibraryPhoto(data) }
                pickerItem = nil
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.mode)
        .animation(.easeOut(duration: 0.2), value: model.showStrip)
        .animation(.spring(duration: 0.3), value: model.shotPreview != nil)
    }

    // MARK: viewfinder (cards float on top, never resize the picture)

    private func viewfinder(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            CameraPreview(session: model.camera.session, token: model.previewToken, mirrored: model.position == .front)
            if model.filterActive { FilterPreview(model: model).allowsHitTesting(false) }
            OverlayView(model: model).allowsHitTesting(false)
            GuideMarkers(model: model)
            if model.flashOverlay { Color.white.opacity(0.7).allowsHitTesting(false) }
            if model.steadying { SteadyRing(progress: model.steadyProgress).allowsHitTesting(false) }
            if let p = model.poseCard, model.seriesActive {
                NextPoseCard(idea: p, countdown: model.autoShotProgress != nil ? model.autoShotRemaining : nil)
                    .frame(maxWidth: width * 0.72).allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { loc in
            model.selectSubject(at: CGPoint(x: loc.x / width, y: loc.y / height))
        }
        .gesture(MagnifyGesture()
            .onChanged { v in
                if pinchStart == nil { pinchStart = model.zoom }
                let z = min(Double(model.camera.maxDisplayZoom), max(Double(model.camera.minDisplayZoom), (pinchStart ?? 1) * v.magnification))
                model.setZoom(z, ramp: false)
            }
            .onEnded { _ in pinchStart = nil })
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    GlassIcon(system: "arrow.triangle.2.circlepath.camera") { model.flipCamera() }
                    if model.camera.hasFlash {
                        GlassIcon(system: model.flash.symbol, on: model.flashWillFire) { model.flash = model.flash.next }
                    }
                    if model.night {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.fill").font(.system(size: 11, weight: .bold))
                            Text("Night").font(.caption.weight(.bold))
                        }
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(Capsule().fill(Color.yellow.opacity(0.22)))
                        .foregroundStyle(.yellow)
                    } else if AppSettings.aiLight && model.aiLightLive {
                        Button { model.aiLightTapped() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: model.aiLightSkip ? "sun.min" : "sun.max.fill").font(.system(size: 11, weight: .bold))
                                Text("AI light").font(.caption.weight(.bold)).strikethrough(model.aiLightSkip)
                            }
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(Capsule().fill(Color.orange.opacity(model.aiLightSkip ? 0.1 : 0.25)))
                            .foregroundStyle(model.aiLightSkip ? Color.orange.opacity(0.55) : Color.orange)
                        }
                    }
                    Spacer()
                    if model.mode == .guide {
                        if model.autoShotProgress != nil {
                            Button { model.cancelAutoShot() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "timer").font(.system(size: 12, weight: .bold))
                                    Text("Shooting in \(model.autoShotRemaining)").font(.caption.weight(.bold)).monospacedDigit()
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                                }
                                .padding(.horizontal, 11).frame(height: 28)
                                .background(Capsule().fill(Color.mint.opacity(0.3)))
                                .foregroundStyle(.white)
                            }
                        } else {
                            HStack(spacing: 6) {
                                AlphaAvatar(size: 18)
                                Text(model.locked ? "Locked in" : "Recommended framing").font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(Capsule().fill(.black.opacity(0.45)))
                            .foregroundStyle(.white)
                        }
                    }
                    Spacer()
                    GlassIcon(system: "grid", on: model.grid) { model.grid.toggle() }
                    GlassIcon(system: "gearshape") { model.showSettings = true }
                }
                if model.seriesActive {
                    HStack {
                        Text("Pose series · \(model.poseIndex + 1) of \(model.currentPoses.count)").font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).frame(height: 28).background(Capsule().fill(.black.opacity(0.5)))
                        Spacer()
                        Button { model.finishSeries() } label: {
                            Text("Done").font(.caption.weight(.bold)).padding(.horizontal, 14).frame(height: 28)
                                .background(Capsule().fill(.black.opacity(0.5)))
                        }
                    }
                    .foregroundStyle(.white)
                }
                if model.chosen != nil && (model.mode == .live || model.mode == .distance) {
                    Button { model.clearSubject() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "scope").font(.system(size: 12, weight: .bold))
                            Text(model.coachSubject == nil ? "Finding your subject…" : "Your subject").font(.caption.weight(.semibold))
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        }
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(Capsule().fill(Color.cyan.opacity(0.25)))
                        .foregroundStyle(.cyan)
                    }
                }
                if let t = model.toast {
                    ToastView(text: t, undo: model.toastUndo, actionLabel: model.toastActionLabel).frame(maxWidth: width - 20)
                }
            }
            .padding(10)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if model.mode == .distance { DistanceCard(model: model).frame(maxWidth: width - 20) }
                if model.mode == .scan { ScanBadge() }
                if model.poseStripVisible { PoseStrip(model: model).frame(maxWidth: width - 16) }
                ZoomChips(model: model)
            }
            .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay {
            if model.locked {
                RoundedRectangle(cornerRadius: 26)
                    .strokeBorder(AngularGradient(colors: [.cyan, .pink, .yellow, .mint, .cyan], center: .center), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: row under the viewfinder

    private var belowRow: some View {
        HStack {
            Button { withAnimation { model.showStrip.toggle() } } label: {
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(LinearGradient(colors: [model.filter.swatch.0, model.filter.swatch.1], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 26, height: 26)
                        .overlay(alignment: .topTrailing) {
                            if model.autoFilter { Text("α").font(.system(size: 9, weight: .heavy)).padding(2).background(Circle().fill(.cyan)).foregroundStyle(.black).offset(x: 5, y: -5) }
                        }
                    Text(model.autoFilter ? "Auto · \(model.filter.name)" : model.filter.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }
                .frame(width: 92)
            }
            .foregroundStyle(.white)

            Spacer()

            if model.mode == .live {
                Button { model.coachButton() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "viewfinder").font(.system(size: 15, weight: .semibold))
                        Text("Compose").font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .foregroundStyle(.white)
            } else if model.mode == .guide || model.mode == .options {
                Button { model.switchComposition() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.on.rectangle").font(.system(size: 13, weight: .semibold))
                        Text("Switch composition").font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                    }
                    .padding(.horizontal, 14).frame(height: 38)
                    .background(Capsule().fill(Color(red: 0.25, green: 0.17, blue: 0.13)))
                }
                .foregroundStyle(Color(red: 1, green: 0.86, blue: 0.76))
            } else {
                Color.clear.frame(width: 10, height: 38)
            }

            Spacer()

            PhotosPicker(selection: $pickerItem, matching: .images) {
                VStack(spacing: 3) {
                    Image(systemName: "photo.badge.magnifyingglass").font(.system(size: 20))
                    Text("Edit photo").font(.system(size: 10, weight: .medium))
                }
                .frame(width: 92)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
    }

    // MARK: bottom controls (Alpha is the shutter, like Romy)

    private var controls: some View {
        HStack {
            Button { model.openLastShot() } label: {
                Group {
                    if let t = model.lastThumb { Image(uiImage: t).resizable().scaledToFill() } else { Color.white.opacity(0.08) }
                }
                .frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.white.opacity(0.15)))
                .overlay { if model.saving { ProgressView().tint(.white) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { model.shutter() } label: {
                ZStack {
                    Circle().strokeBorder(model.locked
                        ? AnyShapeStyle(AngularGradient(colors: [.cyan, .pink, .yellow, .mint, .cyan], center: .center))
                        : AnyShapeStyle(Color.white.opacity(0.9)), lineWidth: 4)
                        .frame(width: 86, height: 86)
                    if let p = model.autoShotProgress {
                        Circle().trim(from: 0, to: p)
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 92, height: 92)
                            .animation(.linear(duration: 0.05), value: p)
                    }
                    AlphaAvatar(size: 70)
                }
            }
            .buttonStyle(ShutterStyle())

            Group {
                if model.mode == .live {
                    Color.clear.frame(width: 54, height: 54)
                } else if model.seriesActive {
                    Button { model.skipPose() } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "forward.end").font(.system(size: 20, weight: .medium))
                            Text("Skip pose").font(.system(size: 10, weight: .medium))
                        }
                    }
                    .foregroundStyle(.white)
                } else {
                    Button { model.exitCoach() } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "xmark").font(.system(size: 20, weight: .medium))
                            Text("Exit composing").font(.system(size: 10, weight: .medium))
                        }
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
    }
}

struct GlassIcon: View {
    let system: String
    var on = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.35)))
        }
        .foregroundStyle(on ? .yellow : .white)
    }
}

struct ScanBadge: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("Analysing the composition").font(.subheadline.weight(.semibold))
            Text("Hold the phone steady, don't move").font(.caption).foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
    }
}

struct ShotPreviewView: View {
    let image: UIImage
    var before: UIImage? = nil
    var labels: [String] = []
    var note = "Saved to Photos"
    @State private var wipe: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(spacing: 12) {
                if !labels.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 12, weight: .bold)).foregroundStyle(.orange)
                        Text(labels.joined(separator: " · ")).font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                ZStack {
                    if let b = before {
                        // Before on the left of the line, after on the right; the line sweeps across.
                        Image(uiImage: b).resizable().scaledToFit()
                        Image(uiImage: image).resizable().scaledToFit()
                            .mask(GeometryReader { g in
                                Rectangle().frame(width: g.size.width * (1 - wipe)).frame(maxWidth: .infinity, alignment: .trailing)
                            })
                        GeometryReader { g in
                            Rectangle().fill(.white).frame(width: 2).position(x: g.size.width * wipe, y: g.size.height / 2)
                                .opacity(wipe > 0.01 && wipe < 0.99 ? 1 : 0)
                        }
                    } else {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 16)
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(note).font(.subheadline.weight(.semibold))
                }
            }
        }
        .onAppear {
            guard before != nil else { return }
            wipe = 1
            withAnimation(.easeInOut(duration: 1.3).delay(0.35)) { wipe = 0 }
        }
    }
}

/// Numbered pose ideas, shown once the rings lock on a person.
struct PoseStrip: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("α  Pose ideas").font(.caption.weight(.semibold))
                Spacer()
                if !model.seriesActive {
                    Button("Hide") { model.hidePoses() }.font(.caption).foregroundStyle(.white.opacity(0.7))
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(model.currentPoses.enumerated()), id: \.offset) { i, idea in
                        Button { model.choosePose(i) } label: {
                            VStack(spacing: 2) {
                                PoseFigure(pose: idea.pose, color: i == model.poseIndex ? .mint : .white, line: 1.8).frame(width: 40, height: 44)
                                Text("\(i + 1) \(idea.pose.name)").font(.system(size: 10, weight: .semibold)).lineLimit(1)
                                Text(idea.tip).font(.system(size: 9)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(5).frame(width: 96, height: 98)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(i == model.poseIndex ? Color.mint : .clear, lineWidth: 1.5))
                        }
                        .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.7)))
    }
}

/// "Next: …" between shots in a pose series.
struct NextPoseCard: View {
    let idea: PoseIdea
    let countdown: Int?
    var body: some View {
        VStack(spacing: 6) {
            PoseFigure(pose: idea.pose, color: .mint, line: 2.2).frame(width: 56, height: 62)
            Text("Next: \(idea.pose.name)").font(.headline)
            Text(idea.tip).font(.footnote).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            if let c = countdown { Text("Shooting in \(c)…").font(.caption.weight(.semibold)).foregroundStyle(.mint) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.8)))
        .foregroundStyle(.white)
    }
}

struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.92 : 1).animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct IconButton: View {
    let system: String
    var on = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 18)).frame(width: 44, height: 44)
        }
        .foregroundStyle(on ? .yellow : .white)
    }
}

struct AlphaAvatar: View {
    var size: CGFloat = 46
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red: 0.79, green: 0.96, blue: 1), Color(red: 0.23, green: 0.65, blue: 0.84), Color(red: 0.04, green: 0.24, blue: 0.36)],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.7))
            Text("α").font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

struct SteadyRing: View {
    let progress: Double
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().stroke(.white.opacity(0.25), lineWidth: 5)
                Circle().trim(from: 0, to: progress).stroke(Color.yellow, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                Image(systemName: "moon.fill").font(.system(size: 22)).foregroundStyle(.yellow)
            }
            .frame(width: 72, height: 72)
            Text("Hold still").font(.headline).foregroundStyle(.white)
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
    }
}

struct ToastView: View {
    let text: String
    let undo: (() -> Void)?
    var actionLabel = "Undo"
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AlphaAvatar(size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Alpha").font(.caption.weight(.semibold)).foregroundStyle(Color(red: 1, green: 0.72, blue: 0.63))
                Text(text).font(.subheadline).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let undo { Button(actionLabel, action: undo).font(.footnote.weight(.semibold)).padding(.horizontal, 10).frame(height: 30).background(Capsule().fill(.white.opacity(0.14))).foregroundStyle(.white) }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct DistanceCard: View {
    let model: AppModel
    var body: some View {
        let c = model.card
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AlphaAvatar(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Alpha").font(.caption2.weight(.semibold)).foregroundStyle(Color(red: 1, green: 0.72, blue: 0.63))
                    Text(c.title).font(.headline).foregroundStyle(.white)
                    Text(c.sub).font(.footnote).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if !c.tag.isEmpty {
                    Text(c.tag).font(.footnote.weight(.bold)).padding(.horizontal, 10).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 10).fill(tagColor(c.tagStyle).opacity(0.2)))
                        .foregroundStyle(tagColor(c.tagStyle))
                }
            }
            if let m = c.meter {
                VStack(spacing: 6) {
                    HStack {
                        VStack(alignment: .leading) { Text("Closest").font(.caption2.bold()); Text("subject stands out").font(.caption2) }
                        Spacer()
                        VStack(alignment: .trailing) { Text("Farthest").font(.caption2.bold()); Text("more of the scene").font(.caption2) }
                    }.foregroundStyle(.white.opacity(0.7))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.15)).frame(height: 4)
                            Capsule().fill(Color.green.opacity(0.6)).frame(width: geo.size.width * (1.9 / 4.2), height: 4).offset(x: geo.size.width * (0.8 / 4.2))
                            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 10)).foregroundStyle(.white)
                                .offset(x: geo.size.width * m - 5, y: -9)
                        }
                    }.frame(height: 8)
                }
            }
            VStack(spacing: 6) {
                Button { model.startScan() } label: {
                    Text("Start composing").font(.headline).frame(maxWidth: .infinity).frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white)).foregroundStyle(.black)
                }
                if c.showSkip {
                    Button("Can't step back? Compose as is") { model.startScan() }.font(.footnote).underline().foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
    }

    private func tagColor(_ s: Int) -> Color { s == 1 ? .green : s == 2 ? .orange : .cyan }
}

struct ZoomChips: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 6) {
            ForEach(model.zoomChips, id: \.self) { z in
                let on = isOn(z)
                Button { model.setZoom(z) } label: {
                    Text(label(z, on: on)).font(.caption.weight(.bold)).frame(minWidth: 34, minHeight: 30)
                        .background(Circle().fill(Color.black.opacity(on ? 0.55 : 0.0)))
                        .foregroundStyle(on ? .yellow : .white)
                }
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.black.opacity(0.35)))
    }

    private func nearest() -> Double {
        model.zoomChips.min(by: { abs($0 - model.zoom) < abs($1 - model.zoom) }) ?? 1
    }
    private func isOn(_ z: Double) -> Bool { nearest() == z }
    private func label(_ z: Double, on: Bool) -> String {
        if on {
            let v = model.zoom
            return (abs(v - v.rounded()) < 0.05 ? String(Int(v.rounded())) : String(format: "%.1f", v)) + "×"
        }
        return z == 0.5 ? ".5" : (z == z.rounded() ? String(Int(z)) : String(format: "%.1f", z))
    }
}

struct DeniedView: View {
    var body: some View {
        VStack(spacing: 14) {
            AlphaAvatar(size: 90)
            Text("Camera access needed").font(.title2.bold())
            Text("Alpha needs the camera to coach your shots. Turn it on in Settings › Alpha › Camera.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }.buttonStyle(.borderedProminent)
        }.padding(32)
    }
}
