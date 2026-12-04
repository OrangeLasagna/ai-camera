import SwiftUI
import AVKit
import PhotosUI

struct CameraScreen: View {
    @Bindable var model: AppModel
    @State private var pickerItem: PhotosPickerItem?
    @State private var pinchStart: Double?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if model.denied {
                DeniedView()
            } else {
                VStack(spacing: 10) {
                    topBar
                    viewfinder
                    underRow
                    if model.showStrip { FilterStrip(model: model) }
                    Spacer(minLength: 0)
                    controls
                }
            }
            if model.mode == .options, let plan = model.plan {
                VStack { Spacer(); OptionsSheet(model: model, plan: plan) }
                    .transition(.move(edge: .bottom))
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
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self) { model.openLibraryPhoto(data) }
                pickerItem = nil
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.mode)
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            IconButton(system: "gearshape") { model.showSettings = true }
            Spacer()
            Text(statusText).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 18)).frame(width: 44, height: 44)
            }.foregroundStyle(.white)
            IconButton(system: "grid", on: model.grid) { model.grid.toggle() }
            IconButton(system: "arrow.triangle.2.circlepath.camera") { model.flipCamera() }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    private var statusText: String {
        switch model.mode {
        case .live: return model.started ? "Alpha sees: \(model.snap.category.label.lowercased())" : ""
        case .distance: return "Alpha coach"
        case .scan: return "Alpha is thinking…"
        case .options: return "Pick a framing"
        case .guide: return model.locked ? "Locked in: press the shutter" : "Line up the two rings"
        }
    }

    private var viewfinder: some View {
        ZStack {
            CameraPreview(session: model.camera.session, token: model.previewToken, mirrored: model.position == .front)
            if model.filterActive { FilterPreview(model: model).allowsHitTesting(false) }
            OverlayView(model: model).allowsHitTesting(false)
            if model.flash { Color.white.opacity(0.7).allowsHitTesting(false) }
            VStack(spacing: 8) {
                if let t = model.toast { ToastView(text: t, undo: model.toastUndo) }
                Spacer()
                if model.mode == .distance { DistanceCard(model: model) }
                ZoomChips(model: model)
            }
            .padding(10)
            if model.locked {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(AngularGradient(colors: [.cyan, .pink, .yellow, .mint, .cyan], center: .center), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .padding(.horizontal, 6)
        .gesture(MagnifyGesture()
            .onChanged { v in
                guard model.mode != .guide else { return }
                if pinchStart == nil { pinchStart = model.zoom }
                let z = min(Double(model.camera.maxDisplayZoom), max(Double(model.camera.minDisplayZoom), (pinchStart ?? 1) * v.magnification))
                model.setZoom(z, ramp: false)
            }
            .onEnded { _ in pinchStart = nil })
    }

    private var underRow: some View {
        HStack(spacing: 10) {
            if model.mode == .guide {
                Button { model.switchComposition() } label: {
                    Label("Switch composition", systemImage: "rectangle.split.2x1").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 36).background(Capsule().fill(Color(red: 0.23, green: 0.16, blue: 0.13)))
                }.foregroundStyle(Color(red: 1, green: 0.85, blue: 0.76))
            }
            Button { withAnimation { model.showStrip.toggle() } } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [model.filter.swatch.0, model.filter.swatch.1], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 18, height: 18)
                    Text(model.filter.name).font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14).frame(height: 36).background(Capsule().fill(Color.white.opacity(0.1)))
            }.foregroundStyle(.white)
        }
    }

    private var controls: some View {
        HStack {
            Button { model.openLastShot() } label: {
                Group {
                    if let t = model.lastThumb { Image(uiImage: t).resizable().scaledToFill() } else { Color.white.opacity(0.08) }
                }
                .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.15)))
                .overlay { if model.saving { ProgressView().tint(.white) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { model.shutter() } label: {
                ZStack {
                    Circle().strokeBorder(model.locked
                        ? AnyShapeStyle(AngularGradient(colors: [.cyan, .pink, .yellow, .mint, .cyan], center: .center))
                        : AnyShapeStyle(Color.white), lineWidth: 4)
                        .frame(width: 80, height: 80)
                    Circle().fill(.white).frame(width: 64, height: 64)
                }
            }
            .buttonStyle(ShutterStyle())

            Button { model.coachButton() } label: {
                VStack(spacing: 3) {
                    AlphaAvatar(size: 48).overlay(Circle().stroke(model.mode == .live ? .clear : .cyan, lineWidth: 2).padding(-3))
                    Text(model.mode == .live ? "Coach" : "Exit").font(.caption2).foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 8)
        .frame(height: 110)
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

struct ToastView: View {
    let text: String
    let undo: (() -> Void)?
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AlphaAvatar(size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Alpha").font(.caption.weight(.semibold)).foregroundStyle(Color(red: 1, green: 0.72, blue: 0.63))
                Text(text).font(.subheadline).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let undo { Button("Undo", action: undo).font(.footnote.weight(.semibold)).padding(.horizontal, 10).frame(height: 30).background(Capsule().fill(.white.opacity(0.14))).foregroundStyle(.white) }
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
