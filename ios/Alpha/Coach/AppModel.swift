import SwiftUI
import AVFoundation
import CoreImage
import CoreMotion
import Photos
import Vision
import ImageIO

enum CoachMode { case live, distance, scan, options, guide }

enum FlashSetting: String, CaseIterable {
    case off, auto, on
    var next: FlashSetting { self == .off ? .auto : self == .auto ? .on : .off }
    var symbol: String { self == .off ? "bolt.slash.fill" : self == .auto ? "bolt.badge.automatic.fill" : "bolt.fill" }
}

struct DistanceCardState {
    var title = "Looking for your subject…"
    var sub = "Point the camera at what you want to shoot."
    var tag = ""
    var tagStyle = 0          // 0 info, 1 ok, 2 warn
    var meter: Double?        // 0...1 position of the current distance
    var showSkip = false
}

struct GuideState {
    enum Phase { case show, aim }
    var option: ShotOption
    var crop: NRect
    var snapZoom: Double
    var targetZoom: Double
    var subjectKind: Subject.Kind?
    var target = CGPoint(x: 0.5, y: 0.5)
    var targetSize = 0.5
    var regionMode = false
    var phase: Phase = .show
    var started = Date()
    var aimStarted = Date()
    var lastZoomFix = Date.distantPast
    var hint2 = false
    var manualZoom = false
    var moving: CGPoint?
    var tracked: NRect?
    var zoomedIn = false
}

struct EditorSession: Identifiable {
    enum Source { case capture, library }
    let id = UUID()
    var data: Data
    var source: Source
    var filterId: String
    var amount: Double
    var crop: NRect = .full
    var plan: ShotPlan?
    var why: String = ""
}

@Observable
final class AppModel {
    @ObservationIgnored let camera = CameraService()
    @ObservationIgnored private let vision = VisionEngine()
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var frameFilter: (AlphaFilter, Double)?
    @ObservationIgnored private var frameIndex = 0
    @ObservationIgnored private var snapshotRequest: ((CGImage) -> Void)?
    @ObservationIgnored weak var filterView: FilterMTKView?
    @ObservationIgnored private var tracker: VNTrackObjectRequest?
    @ObservationIgnored private var trackerCommand: NRect??
    @ObservationIgnored private let sequence = VNSequenceRequestHandler()

    // camera state
    var started = false
    var denied = false
    var previewToken = 0
    var position: AVCaptureDevice.Position = .back
    var zoom: Double = 1
    var zoomChips: [Double] = [1, 2]
    var snap = VisionSnapshot()
    var pitch = 0.0
    var roll = 0.0
    var hasMotion = false

    // filters
    var filterId = "clean_natural" { didSet { pushFilter() } }
    var amount = 1.0 { didSet { pushFilter() } }
    var family = "all"
    var showStrip = false
    var alphaPick: String?
    var autoFilter = UserDefaults.standard.object(forKey: "autoFilter") == nil ? true : UserDefaults.standard.bool(forKey: "autoFilter") {
        didSet { UserDefaults.standard.set(autoFilter, forKey: "autoFilter") }
    }
    @ObservationIgnored private var lastPick = Date.distantPast
    @ObservationIgnored private var pickCandidate: String?
    @ObservationIgnored private var pickSince = Date.distantPast
    var grid = AppSettings.grid { didSet { AppSettings.grid = grid } }

    // coach
    var mode: CoachMode = .live
    var plan: ShotPlan?
    var thumbs: [UUID: UIImage] = [:]
    var guide: GuideState?
    var locked = false
    var card = DistanceCardState()
    var toast: String?
    var toastUndo: (() -> Void)?
    var scanEdges: [CGPoint] = []
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var whyTask: Task<Void, Never>?
    @ObservationIgnored private var distHist: [(t: Date, d: Double, cx: Double)] = []
    @ObservationIgnored private var holdSince: Date?
    @ObservationIgnored private var autoStarted = false
    @ObservationIgnored private var lastCard = Date.distantPast
    @ObservationIgnored private var snapImage: CGImage?
    @ObservationIgnored private var snapSubject: Subject?
    @ObservationIgnored private var snapZoom = 1.0
    @ObservationIgnored private var planTask: Task<Void, Never>?
    @ObservationIgnored private var prevFilter: (String, Double)?
    @ObservationIgnored private var unlockSince: Date?
    @ObservationIgnored private var noSubjectSince: Date?

    // capture
    var flashOverlay = false
    var shotPreview: UIImage?
    var flash = FlashSetting(rawValue: UserDefaults.standard.string(forKey: "flash") ?? "auto") ?? .auto {
        didSet { UserDefaults.standard.set(flash.rawValue, forKey: "flash") }
    }
    var flashScene = false
    var night = false
    var steadying = false
    var steadyProgress = 0.0
    var toastActionLabel = "Undo"
    @ObservationIgnored private var rotRate = 0.0
    @ObservationIgnored private var nightScore = 0.0
    @ObservationIgnored private var lastNightAdvice = Date.distantPast
    var saving = false
    var lastThumb: UIImage?
    @ObservationIgnored var lastShot: EditorSession?
    var editor: EditorSession?
    var showSettings = false

    var filter: AlphaFilter { FilterLibrary.byId(filterId) }

    // MARK: start

    func start() {
        guard !started else { return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                guard ok else { self.denied = true; return }
                self.camera.onFrame = { [weak self] pb in self?.handleFrame(pb) }
                self.camera.onSystemZoom = { [weak self] z in self?.zoom = Double(z) }
                self.camera.onShutter = { [weak self] in self?.flashNow() }
                self.camera.onFlashScene = { [weak self] v in self?.flashScene = v }
                self.camera.start(position: self.position) { ok in
                    self.started = ok
                    self.previewToken += 1
                    self.zoom = 1
                    self.refreshZoomChips()
                }
                self.startMotion()
                self.pushFilter()
            }
        }
    }

    func appBecameActive() { if started { camera.resume() } }
    func appWentBackground() { camera.stop() }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let g = m?.gravity else { return }
            self.hasMotion = true
            self.roll = atan2(g.x, -g.y) * 180 / .pi
            self.pitch = asin(max(-1, min(1, g.z))) * 180 / .pi
            if let r = m?.rotationRate { self.rotRate = sqrt(r.x * r.x + r.y * r.y + r.z * r.z) }
        }
    }

    func flipCamera() {
        if mode != .live { exitCoach() }
        position = position == .back ? .front : .back
        camera.start(position: position) { ok in
            self.started = ok
            self.previewToken += 1
            self.zoom = 1
            self.refreshZoomChips()
        }
    }

    private func refreshZoomChips() {
        var chips: [Double] = []
        if camera.minDisplayZoom <= 0.6 { chips.append(0.5) }
        chips.append(1)
        if camera.maxDisplayZoom >= 2 { chips.append(2) }
        if let d = camera.device, d.isVirtualDevice, d.constituentDevices.contains(where: { $0.deviceType == .builtInTelephotoCamera }),
           let last = d.virtualDeviceSwitchOverVideoZoomFactors.last {
            let tele = (Double(truncating: last) / Double(camera.zoomBase) * 10).rounded() / 10
            if tele > 2.5 { chips.append(tele) }
            if tele * 2 <= Double(camera.maxDisplayZoom) { chips.append(tele * 2) }
        }
        zoomChips = chips
    }

    func setZoom(_ z: Double, ramp: Bool = true) {
        if mode == .guide, var g = guide { g.manualZoom = true; guide = g }
        zoom = z
        camera.setZoom(CGFloat(z), ramp: ramp)
    }

    // MARK: frames (video queue)

    private func handleFrame(_ pb: CVPixelBuffer) {
        frameIndex += 1
        lock.lock()
        let ff = frameFilter
        let snapReq = snapshotRequest
        snapshotRequest = nil
        let cmd = trackerCommand
        trackerCommand = nil
        lock.unlock()

        if let ff = ff, let view = filterView {
            let out = FilterRenderer.shared.apply(ff.0, to: CIImage(cvPixelBuffer: pb), amount: ff.1, seed: Double(frameIndex % 50))
            view.enqueue(out)
        }

        if let req = snapReq {
            let img = CIImage(cvPixelBuffer: pb)
            let s = 768 / img.extent.width
            if let cg = FilterRenderer.shared.cgImage(img.transformed(by: CGAffineTransform(scaleX: s, y: s))) {
                DispatchQueue.main.async { req(cg) }
            }
        }

        if let c = cmd {
            if let r = c {
                let box = CGRect(x: max(0, r.x), y: max(0, 1 - r.y - r.h), width: min(1, r.w), height: min(1, r.h))
                let t = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: box))
                t.trackingLevel = .accurate
                tracker = t
            } else {
                tracker = nil
            }
        }
        if let t = tracker {
            try? sequence.perform([t], on: pb, orientation: .up)
            if let obs = t.results?.first as? VNDetectedObjectObservation {
                t.inputObservation = obs
                let b = obs.boundingBox
                let r = NRect(x: b.minX, y: 1 - b.maxY, w: b.width, h: b.height)
                let conf = Double(obs.confidence)
                DispatchQueue.main.async { self.trackedUpdate(r, conf) }
            }
        }

        if frameIndex % 2 == 0 {
            let s = vision.process(pb, longSideFOV: camera.longSideFOV)
            DispatchQueue.main.async { self.visionUpdate(s) }
        }
    }

    private func pushFilter() {
        let f = FilterLibrary.byId(filterId)
        lock.lock()
        frameFilter = f.id == "original" ? nil : (f, amount)
        lock.unlock()
    }

    var filterActive: Bool { filterId != "original" }

    private func requestSnapshot(_ cb: @escaping (CGImage) -> Void) {
        lock.lock(); snapshotRequest = cb; lock.unlock()
    }

    private func track(_ r: NRect?) {
        lock.lock(); trackerCommand = .some(r); lock.unlock()
    }

    // MARK: vision updates (main)

    private func visionUpdate(_ s: VisionSnapshot) {
        snap = s
        let now = Date()
        updateNight(s)
        if mode == .live || mode == .distance { autoPick(s, now) }
        switch mode {
        case .live: break
        case .distance: updateDistance(now)
        case .guide: guideTick(now)
        default: break
        }
    }

    // MARK: night

    /// Darkness from exposure (ISO, shutter time) and picture brightness, with hysteresis.
    private func updateNight(_ s: VisionSnapshot) {
        let e = camera.exposure
        let isoN = min(1, max(0, (e.iso / max(1, e.maxISO) - 0.2) / 0.4))
        let durN = min(1, max(0, (e.seconds - 1.0 / 40) / (1.0 / 15 - 1.0 / 40)))
        let lumaN = min(1, max(0, (0.3 - s.stats.luma) / 0.2))
        let raw = max(lumaN, 0.6 * isoN + 0.4 * durN)
        nightScore += (raw - nightScore) * 0.15
        if !night && nightScore > 0.6 {
            night = true
            nightAdvice()
        } else if night && nightScore < 0.35 {
            night = false
        }
    }

    private var closePortrait: Bool {
        snap.category == .portrait && (snap.person?.distance ?? 9) < 3.5
    }

    /// What the flash will actually do. In Auto, Alpha keeps it off for night scenes without a close person so lights glow.
    var effectiveFlash: AVCaptureDevice.FlashMode {
        switch flash {
        case .off: return .off
        case .on: return .on
        case .auto: return night && !closePortrait ? .off : .auto
        }
    }

    var flashWillFire: Bool { effectiveFlash == .on || (effectiveFlash == .auto && flashScene) }

    private func nightAdvice() {
        guard Date().timeIntervalSince(lastNightAdvice) > 90, mode == .live || mode == .distance else { return }
        lastNightAdvice = Date()
        if closePortrait {
            if flash == .off {
                show(toast: "It's dark. Turn the flash on for a sharp portrait, and I'll pair it with CCD Glow for the classic digicam flash look.", action: "Flash on") { [weak self] in
                    self?.flash = .on
                    self?.toast = nil
                }
            } else {
                show(toast: "It's dark. Flash is ready for the portrait, and I'll use CCD Glow for that digicam flash look.")
            }
        } else if [SceneCategory.street, .landscape, .architecture, .scene].contains(snap.category) {
            if flash == .on {
                show(toast: "Night scene. Flash will flatten the lights, so Auto lets them glow. Hold still when you shoot.", action: "Use Auto") { [weak self] in
                    self?.flash = .auto
                    self?.toast = nil
                }
            } else {
                show(toast: "Night scene. I'll keep the flash off so the lights glow and use Cine 800T. Hold still when you shoot.")
            }
        } else {
            show(toast: "Low light. I'll keep the mood without flash. Hold the phone steady and I'll wait for a sharp moment.")
        }
    }

    /// Alpha's live filter choice; in Auto mode it is applied once it has been stable for ~1.5 s.
    private func autoPick(_ s: VisionSnapshot, _ now: Date) {
        guard now.timeIntervalSince(lastPick) > 0.5 else { return }
        lastPick = now
        let p = FilterLibrary.pick(category: s.category, stats: s.stats, labels: s.labels, night: night, flash: flashWillFire)
        alphaPick = p.id
        guard autoFilter else { return }
        if p.id != pickCandidate { pickCandidate = p.id; pickSince = now; return }
        if p.id != filterId && now.timeIntervalSince(pickSince) > 1.5 {
            filterId = p.id
            amount = p.strength
        }
    }

    func setAutoFilter(_ on: Bool) {
        autoFilter = on
        if on, let p = alphaPick { filterId = p; amount = 0.85 }
    }

    func chooseFilter(_ id: String) {
        autoFilter = false
        filterId = id
        if id == "original" { amount = 1 } else if amount < 0.3 { amount = 0.85 }
    }

    // MARK: toast

    func show(toast text: String, action label: String = "Undo", undo: (() -> Void)? = nil) {
        toast = text
        toastActionLabel = label
        toastUndo = undo
        toastTask?.cancel()
        let secs = max(4.5, Double(text.count) * 0.07)
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            if !Task.isCancelled { self?.toast = nil; self?.toastUndo = nil }
        }
    }

    // MARK: coach flow

    func coachButton() {
        if mode == .live { startCoach() } else { exitCoach() }
    }

    func startCoach() {
        if zoom < 1 { setZoom(1, ramp: false) }
        mode = .distance
        autoStarted = false
        holdSince = nil
        distHist = []
        showStrip = false
        card = DistanceCardState()
    }

    /// After a coached shot: forget the old plan and start fresh (no automatic re-analysis until the scene changes).
    private func resetAfterShot() {
        guard mode != .live else { return }
        whyTask?.cancel()
        planTask?.cancel()
        track(nil)
        plan = nil
        guide = nil
        locked = false
        thumbs = [:]
        if let p = prevFilter, !autoFilter { filterId = p.0; amount = p.1 }
        prevFilter = nil
        mode = .distance
        autoStarted = true
        holdSince = nil
        distHist = []
        card = DistanceCardState()
        show(toast: "Saved. Point at your next shot and tap Start composing, or tap Exit composing.")
    }

    func exitCoach() {
        planTask?.cancel()
        whyTask?.cancel()
        track(nil)
        mode = .live
        plan = nil
        guide = nil
        locked = false
        toast = nil
        thumbs = [:]
        if let p = prevFilter, !autoFilter { filterId = p.0; amount = p.1 }
        prevFilter = nil
    }

    private func updateDistance(_ now: Date) {
        guard now.timeIntervalSince(lastCard) > 0.3 else { return }
        lastCard = now
        var c = DistanceCardState()
        if snap.person == nil {
            if noSubjectSince == nil { noSubjectSince = now }
            if let t = noSubjectSince, now.timeIntervalSince(t) > 1.2 { autoStarted = false }
        } else {
            noSubjectSince = nil
        }
        if snap.category == .portrait, let p = snap.person, let d = p.distance, position == .back {
            c.meter = min(1, max(0, (d - 0.8) / 4.2))
            distHist = distHist.filter { now.timeIntervalSince($0.t) < 1.1 }
            distHist.append((now, d, p.box.cx))
            let moving = distHist.count > 2 && (abs(distHist[0].d - d) > 0.18 || abs(distHist[0].cx - p.box.cx) > 0.05)
            let good = (p.feet || d >= 1.6) && d <= 5
            if good && !moving {
                if holdSince == nil { holdSince = now }
                c.title = "Distance good, hold still"
                c.sub = String(format: "About %.1f m. Starting the analysis in a moment…", d)
                c.tag = "✓ Good distance"; c.tagStyle = 1
                card = c
                if !autoStarted, let h = holdSince, now.timeIntervalSince(h) > 1.5 { autoStarted = true; startScan() }
                return
            }
            holdSince = nil
            if moving {
                c.title = good ? "Nearly there" : d < 1.6 ? "Step back a little more" : "Come a little closer"
                c.sub = String(format: "About %.1f m. Keep going, I'm watching the distance.", d)
                c.tag = "↔ Adjusting"; c.tagStyle = 0; c.showSkip = !good
            } else if !p.feet && d < 1.6 {
                c.title = "Step back a little"
                c.sub = String(format: "About %.1f m. Leaving room around them gives me more ways to frame.", 2.0 - d)
                c.tag = "↙ Step back"; c.tagStyle = 2; c.showSkip = true
            } else {
                c.title = "Move a little closer"
                c.sub = String(format: "About %.1f m, so they stand out from the background.", d - 3.5)
                c.tag = "Closer"; c.tagStyle = 2; c.showSkip = true
            }
        } else {
            let sub = snap.mainSubject
            c.title = snap.category == .portrait ? "Subject found" : "\(snap.category.label) scene"
            c.sub = sub != nil && sub!.kind == .object ? "I can see your subject. Hold steady and I'll plan the best framings." : "Hold steady and I'll plan the best framings."
            c.tag = snap.category.label; c.tagStyle = 0
        }
        card = c
    }

    func startScan() {
        guard mode == .distance || mode == .options else { return }
        mode = .scan
        thumbs = [:]
        snapImage = nil
        plan = nil
        scanEdges = snap.edges.isEmpty ? (0..<120).map { _ in CGPoint(x: Double.random(in: 0...1), y: Double.random(in: 0...1)) } : snap.edges
        show(toast: "Analysing the composition. Hold the phone steady…")
        var summary = snap.summary()
        summary["night"] = night
        summary["flash"] = flash.rawValue
        summary["flash_will_fire"] = flashWillFire
        let fallbackSnap = snap
        snapSubject = snap.mainSubject
        snapZoom = zoom
        requestSnapshot { [weak self] cg in
            guard let self, self.mode == .scan else { return }
            self.snapImage = cg
            self.planTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let started = Date()
                var plan: ShotPlan
                if let block = Spend.check() {
                    plan = Planner.planOnDevice(fallbackSnap)
                    plan.note = block == .noKey ? "Add your Claude API key in Settings for Alpha's full analysis. These are on-device suggestions."
                        : String(format: "You've reached this month's US$%.2f cap, so these are on-device suggestions.", AppSettings.cap)
                } else {
                    do {
                        let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.85) ?? Data()
                        plan = try await Planner.planWithClaude(jpeg: jpeg, context: summary)
                    } catch {
                        plan = Planner.planOnDevice(fallbackSnap)
                        plan.note = "Couldn't reach Claude (\(error.localizedDescription)). Showing on-device suggestions."
                    }
                }
                let wait = 1.5 - Date().timeIntervalSince(started)
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, self.mode == .scan else { return }
                self.plan = plan
                self.toast = nil
                self.showOptions()
            }
        }
    }

    func showOptions() {
        guard let plan, let cg = snapImage else { return }
        mode = .options
        locked = false
        var t: [UUID: UIImage] = [:]
        let f = FilterLibrary.byId(plan.filterId)
        for o in plan.options {
            let c = o.crop
            let rect = CGRect(x: c.x * Double(cg.width), y: c.y * Double(cg.height), width: c.w * Double(cg.width), height: c.h * Double(cg.height))
            if let piece = cg.cropping(to: rect) {
                let img = FilterRenderer.shared.apply(f, to: CIImage(cgImage: piece), amount: plan.filterStrength, seed: 3)
                let s = 300 / img.extent.width
                if let out = FilterRenderer.shared.cgImage(img.transformed(by: CGAffineTransform(scaleX: s, y: s))) {
                    t[o.id] = UIImage(cgImage: out)
                }
            }
        }
        thumbs = t
    }

    func startGuide(_ option: ShotOption) {
        guard plan != nil else { return }
        let crop = option.crop
        var g = GuideState(option: option, crop: crop, snapZoom: snapZoom,
                           targetZoom: min(Double(camera.maxDisplayZoom), max(1, snapZoom / crop.w)))
        if let s0 = snapSubject {
            g.subjectKind = s0.kind
            g.target = CGPoint(x: (s0.box.cx - crop.x) / crop.w, y: (s0.box.cy - crop.y) / crop.h)
            g.targetSize = (s0.kind == .person ? s0.box.h : max(s0.box.w, s0.box.h)) / crop.h
        } else {
            g.regionMode = true
            track(crop)
        }
        guide = g
        mode = .guide
        locked = false
        prevFilter = nil
        let how = g.regionMode ? "Slowly turn the phone until the ring sits on the crosshair."
            : "Keep the phone where it is and turn your wrist until the two rings meet."
        show(toast: option.tip.isEmpty ? how : "\(option.tip) \(how)")
    }

    private func trackedUpdate(_ r: NRect, _ conf: Double) {
        guard mode == .guide, var g = guide, g.regionMode, !g.zoomedIn else { return }
        g.tracked = conf > 0.3 ? r : nil
        guide = g
    }

    private func guideTick(_ now: Date) {
        guard var g = guide else { return }
        if g.phase == .show {
            if now.timeIntervalSince(g.started) > 1.1 {
                g.phase = .aim
                g.aimStarted = now
                if !g.regionMode && !g.manualZoom {
                    zoom = g.targetZoom
                    camera.setZoom(CGFloat(g.targetZoom), ramp: true)
                }
            }
            guide = g
            return
        }
        if !locked && !g.hint2 && now.timeIntervalSince(g.aimStarted) > 5 {
            g.hint2 = true
            show(toast: "Now move the phone slowly so the two rings meet.")
        }
        var d = 1.0
        if g.regionMode {
            if g.zoomedIn {
                d = 0
            } else if let r = g.tracked {
                g.moving = CGPoint(x: r.cx, y: r.cy)
                d = hypot(r.cx - 0.5, (r.cy - 0.5) * 4 / 3)
                if d < 0.06 {
                    g.zoomedIn = true
                    track(nil)
                    let z = min(Double(camera.maxDisplayZoom), max(1, zoom / max(r.w, 1.0 / 3.0)))
                    zoom = z
                    camera.setZoom(CGFloat(z), ramp: true)
                }
            } else {
                g.moving = nil
            }
        } else if let sub = snap.mainSubject, sub.kind == g.subjectKind {
            g.moving = CGPoint(x: sub.box.cx, y: sub.box.cy)
            d = hypot(sub.box.cx - g.target.x, (sub.box.cy - g.target.y) * 4 / 3)
            let size = sub.kind == .person ? sub.box.h : max(sub.box.w, sub.box.h)
            if !g.manualZoom, now.timeIntervalSince(g.aimStarted) > 0.9, now.timeIntervalSince(g.lastZoomFix) > 0.6, size > 0.02 {
                let ratio = g.targetSize / size
                if abs(ratio - 1) > 0.1 {
                    let z = min(g.targetZoom * 1.25, max(g.targetZoom * 0.8, zoom * pow(ratio, 0.5)))
                    zoom = z
                    camera.setZoom(CGFloat(z), ramp: true)
                    g.lastZoomFix = now
                }
            }
        } else {
            g.moving = nil
        }
        guide = g
        if !locked && d < 0.06 {
            unlockSince = nil
            lockIn()
        } else if locked && d > 0.16 && !(g.regionMode && g.zoomedIn) {
            if unlockSince == nil { unlockSince = now }
            if let t = unlockSince, now.timeIntervalSince(t) > 0.7 { unlockSince = nil; unlock() }
        } else {
            unlockSince = nil
        }
    }

    var tiltHint: String {
        guard mode == .guide, !locked, let o = guide?.option, hasMotion else { return "" }
        if o.cameraHeight == "overhead" || o.shot == "overhead" { return pitch > -65 ? "Point straight down over it" : "" }
        if o.tilt == "up" && pitch < 4 { return "Tilt the phone up a little" }
        if o.tilt == "down" && pitch > -4 { return "Tilt the phone down a little" }
        if o.tilt == "level" && abs(pitch) > 9 { return pitch > 0 ? "Level the phone (tilt down)" : "Level the phone (tilt up)" }
        return ""
    }

    private func lockIn() {
        guard let plan, let g = guide else { return }
        locked = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if prevFilter == nil {
            prevFilter = (filterId, amount)
            filterId = plan.filterId
            amount = plan.filterStrength
            let f = FilterLibrary.byId(plan.filterId)
            show(toast: "Applied \(f.name). \(plan.filterWhy)") { [weak self] in
                guard let self, let p = self.prevFilter else { return }
                self.filterId = p.0
                self.amount = p.1
                self.toast = nil
            }
            let why = "\(g.option.title): \(g.option.why)"
            whyTask?.cancel()
            whyTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_200_000_000)
                guard let self, !Task.isCancelled, self.locked, self.mode == .guide else { return }
                self.show(toast: why)
            }
        } else {
            show(toast: "Locked in. Press the shutter.")
        }
    }

    private func unlock() {
        locked = false
        if mode == .guide { show(toast: "Lost the framing. Find the ring again.") }
    }

    func switchComposition() {
        guard plan != nil else { return }
        unlockSince = nil
        locked = false
        track(nil)
        guide = nil
        showOptions()
    }

    // MARK: capture

    func flashNow() {
        flashOverlay = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            self?.flashOverlay = false
        }
    }

    /// At night (without flash) wait up to 1.5 s for the phone to be steady before firing.
    func shutter() {
        guard started, !saving, !steadying else { return }
        guard night, position == .back, !flashWillFire else { fire(); return }
        steadying = true
        steadyProgress = 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            let start = Date()
            var stableSince: Date?
            while Date().timeIntervalSince(start) < 1.5 {
                if self.rotRate < 0.06 {
                    if stableSince == nil { stableSince = Date() }
                    if let st = stableSince, Date().timeIntervalSince(st) > 0.35 { break }
                } else {
                    stableSince = nil
                }
                self.steadyProgress = min(1, Date().timeIntervalSince(start) / 1.5)
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            self.steadyProgress = 1
            self.steadying = false
            self.fire()
        }
    }

    private func fire() {
        guard started, !saving else { return }
        saving = true
        var fid = filterId, amt = amount
        let portraitNow = snap.category == .portrait
        var why = mode == .guide && locked && plan != nil ? "\(FilterLibrary.byId(plan!.filterId).name): \(plan!.filterWhy)" : ""
        let auto = autoFilter && !(mode == .guide && locked)
        let planCopy = plan
        let wasCoaching = mode == .guide || mode == .options
        camera.capture(flash: effectiveFlash) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let e):
                self.saving = false
                self.show(toast: "Couldn't take the photo: \(e.localizedDescription)")
            case .success(let shot):
                let data = shot.data
                // Flash on a person in the dark: the classic digicam flash look beats night tones.
                if shot.flashFired && portraitNow && (auto || fid == "film_tungsten") && fid != "ccd_glow" && fid != "original" {
                    fid = "ccd_glow"; amt = 0.85
                    why = "Flash fired, so I used CCD Glow for the classic digicam flash look."
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let out = PhotoPipeline.process(data: data, filterId: fid, amount: amt, crop: nil)
                    DispatchQueue.main.async {
                        Task { @MainActor in
                            do {
                                if let edited = out.data {
                                    try await PhotoPipeline.save(edited: fid == "original" ? nil : edited,
                                                                 original: (fid == "original" || AppSettings.keepOriginal) ? data : nil)
                                }
                                self.lastThumb = out.thumb
                                self.lastShot = EditorSession(data: data, source: .capture, filterId: fid, amount: amt, plan: planCopy, why: why)
                                if let pv = out.preview {
                                    self.shotPreview = pv
                                    Task { @MainActor [weak self] in
                                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                                        if self?.shotPreview === pv { self?.shotPreview = nil }
                                    }
                                }
                                if wasCoaching { self.resetAfterShot() }
                            } catch {
                                self.show(toast: "Couldn't save to Photos: \(error.localizedDescription). Allow Photos access in Settings.")
                            }
                            self.saving = false
                        }
                    }
                }
            }
        }
    }

    func openLastShot() {
        if let s = lastShot { editor = s }
    }

    func openLibraryPhoto(_ data: Data) {
        editor = EditorSession(data: data, source: .library, filterId: "original", amount: 1)
    }
}

/// Full-resolution processing and saving.
enum PhotoPipeline {
    struct Output { var data: Data?; var thumb: UIImage?; var preview: UIImage? }

    static func process(data: Data, filterId: String, amount: Double, crop: NRect?) -> Output {
        let r = FilterRenderer.shared
        guard var img = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return Output() }
        var meta: [String: Any] = [:]
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] { meta = p }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        if let c = crop, c != .full {
            let w = img.extent.width, h = img.extent.height
            let rect = CGRect(x: c.x * w, y: (1 - c.y - c.h) * h, width: c.w * w, height: c.h * h).integral
            img = img.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        }
        var out = r.apply(FilterLibrary.byId(filterId), to: img, amount: amount, seed: 7)
        if AppSettings.watermark { out = r.watermark(out) }
        let encoded = r.encode(out, metadata: meta, heif: AppSettings.heif)
        let s = 240 / out.extent.width
        let thumb = r.cgImage(out.transformed(by: CGAffineTransform(scaleX: s, y: s))).map { UIImage(cgImage: $0) }
        let s2 = 1080 / max(out.extent.width, out.extent.height)
        let preview = r.cgImage(out.transformed(by: CGAffineTransform(scaleX: s2, y: s2))).map { UIImage(cgImage: $0) }
        return Output(data: encoded, thumb: thumb, preview: preview)
    }

    enum SaveError: LocalizedError {
        case denied
        var errorDescription: String? { "Photos access is off" }
    }

    static func save(edited: Data?, original: Data?) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            if let o = original {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: o, options: nil)
            }
            if let e = edited {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: e, options: nil)
            }
        }
    }
}
