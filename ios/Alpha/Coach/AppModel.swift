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

enum ChosenSubject { case person, object }

/// One Euro filter: heavy smoothing when the marker is nearly still (kills jitter),
/// light smoothing when it moves fast (no lag). Positions are normalised 0...1.
struct OneEuro {
    var minCutoff = 1.2
    var beta = 6.0
    var dCutoff = 1.0
    private var x: Double?
    private var y: Double?
    private var dx = 0.0
    private var dy = 0.0
    private var t: Date?

    init() {}

    mutating func reset() { x = nil; y = nil; dx = 0; dy = 0; t = nil }

    private func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    mutating func filter(_ p: CGPoint, _ now: Date) -> CGPoint {
        let vx = Double(p.x), vy = Double(p.y)
        guard let px = x, let py = y, let pt = t else {
            x = vx; y = vy; t = now
            return p
        }
        let dt = max(1.0 / 120.0, now.timeIntervalSince(pt))
        let ad = alpha(dCutoff, dt)
        dx += ad * ((vx - px) / dt - dx)
        dy += ad * ((vy - py) / dt - dy)
        let speed = (dx * dx + dy * dy).squareRoot()
        let a = alpha(minCutoff + beta * speed, dt)
        let nx = px + a * (vx - px)
        let ny = py + a * (vy - py)
        x = nx; y = ny; t = now
        return CGPoint(x: nx, y: ny)
    }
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
    var anchorRel: CGPoint?
    var lastSeen = Date.distantPast
    var zoomChangedAt = Date.distantPast
    var distance = 1.0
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
    var retouch = false
    var albumId: String?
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
    // steadier rings
    @ObservationIgnored private var markerFilter = OneEuro()
    @ObservationIgnored private var lockCandidateSince: Date?
    @ObservationIgnored private var outlierFrames = 0
    // auto-shoot
    var autoShotProgress: Double?        // 0...1 while counting down
    var autoShotRemaining = 0
    var autoShotCancelled = false
    @ObservationIgnored private var autoShootTask: Task<Void, Never>?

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
    // subject chosen by tapping
    var chosen: ChosenSubject?
    var chosenBox: NRect?
    var chosenPerson: PersonInfo?
    @ObservationIgnored private var lastChosenBox: NRect?
    @ObservationIgnored private var trackingSubject = false
    @ObservationIgnored private var hapticTask: Task<Void, Never>?
    @ObservationIgnored private var rotRate = 0.0
    @ObservationIgnored private var nightScore = 0.0
    @ObservationIgnored private var lastNightAdvice = Date.distantPast
    var saving = false
    var lastThumb: UIImage?
    @ObservationIgnored var lastShot: EditorSession?
    var editor: EditorSession?
    var showSettings = false
    var showAlbum = false
    var albumVersion = 0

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
                if let first = AlbumStore.shared.items.first { self.lastThumb = AlbumStore.shared.thumb(first) }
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
        if mode == .guide, var g = guide { g.manualZoom = true; g.zoomChangedAt = Date(); guide = g }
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
        followChosenPerson(s)
        updateNight(s)
        if mode == .live || mode == .distance { autoPick(s, now) }
        switch mode {
        case .live: break
        case .distance: updateDistance(now)
        case .guide: guideTick(now)
        default: break
        }
    }

    // MARK: chosen subject

    /// The subject the coach works with: the one you tapped, otherwise Alpha's own pick.
    var coachSubject: Subject? {
        switch chosen {
        case .person:
            guard let p = chosenPerson else { return nil }
            return Subject(kind: .person, box: p.box, label: "person", head: p.head, chosen: true)
        case .object:
            guard let b = chosenBox else { return nil }
            return Subject(kind: .object, box: b, label: "your subject", chosen: true)
        case nil:
            return snap.mainSubject
        }
    }

    /// The person the coach measures distance to.
    var coachPerson: PersonInfo? {
        switch chosen {
        case .person: return chosenPerson
        case .object: return nil
        case nil: return snap.person
        }
    }

    private func followChosenPerson(_ s: VisionSnapshot) {
        guard chosen == .person, let prev = chosenPerson?.box ?? lastChosenBox else { return }
        let match = s.persons.max(by: { prev.iou($0.box) < prev.iou($1.box) })
        let near = s.persons.min(by: { hypot($0.box.cx - prev.cx, $0.box.cy - prev.cy) < hypot($1.box.cx - prev.cx, $1.box.cy - prev.cy) })
        var found: PersonInfo?
        if let m = match, prev.iou(m.box) > 0.1 { found = m }
        else if let n = near, hypot(n.box.cx - prev.cx, n.box.cy - prev.cy) < 0.15 { found = n }
        guard var f = found else { chosenPerson = nil; chosenBox = nil; return }
        if let old = chosenPerson {
            let a = 0.5, o = old.box, n = f.box
            f.box = NRect(x: o.x + (n.x - o.x) * a, y: o.y + (n.y - o.y) * a, w: o.w + (n.w - o.w) * a, h: o.h + (n.h - o.h) * a)
            if let od = old.distance, let nd = f.distance { f.distance = od + (nd - od) * 0.3 }
        }
        chosenPerson = f
        chosenBox = f.box
        lastChosenBox = f.box
    }

    /// Tap on the viewfinder (normalised point) to choose the subject; tap it again to clear.
    func selectSubject(at p: CGPoint) {
        guard mode == .live || mode == .distance else { return }
        if let b = chosenBox, b.contains(p, pad: 0.02) { clearSubject(); return }
        UISelectionFeedbackGenerator().selectionChanged()
        if let person = snap.persons.filter({ $0.box.contains(p, pad: 0.03) }).min(by: { $0.box.w * $0.box.h < $1.box.w * $1.box.h }) {
            if trackingSubject { track(nil); trackingSubject = false }
            chosen = .person
            chosenPerson = person
            chosenBox = person.box
            lastChosenBox = person.box
            show(toast: "Got it. I'll compose around this person. Tap them again to clear.")
        } else {
            var box = NRect(x: p.x - 0.15, y: p.y - 0.15, w: 0.3, h: 0.3)
            if let sal = snap.salient, sal.contains(p), sal.w < 0.8, sal.h < 0.8 { box = sal }
            box = NRect(x: max(0, box.x), y: max(0, box.y), w: min(box.w, 1 - max(0, box.x)), h: min(box.h, 1 - max(0, box.y)))
            chosen = .object
            chosenPerson = nil
            chosenBox = box
            lastChosenBox = box
            trackingSubject = true
            track(box)
            show(toast: "Got it. I'll compose around what you tapped. Tap it again to clear.")
        }
        autoStarted = false
        holdSince = nil
    }

    private func stopRegionTracking() {
        if !trackingSubject { track(nil) }
    }

    func clearSubject() {
        if trackingSubject { track(nil); trackingSubject = false }
        chosen = nil
        chosenBox = nil
        chosenPerson = nil
        lastChosenBox = nil
        if mode == .live || mode == .distance { show(toast: "Subject cleared. I'll pick the subject myself.") }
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
        (snap.category == .portrait || chosen == .person) && (coachPerson?.distance ?? 9) < 3.5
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
        hapticTask?.cancel()
        stopAutoShoot(resetCancel: true)
        guard mode != .live else { return }
        whyTask?.cancel()
        planTask?.cancel()
        stopRegionTracking()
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
        hapticTask?.cancel()
        stopAutoShoot(resetCancel: true)
        planTask?.cancel()
        whyTask?.cancel()
        stopRegionTracking()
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
        if coachSubject == nil {
            if noSubjectSince == nil { noSubjectSince = now }
            if let t = noSubjectSince, now.timeIntervalSince(t) > 1.2 { autoStarted = false }
        } else {
            noSubjectSince = nil
        }
        if snap.category == .portrait || chosen == .person, let p = coachPerson, let d = p.distance, position == .back {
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
            let sub = coachSubject
            if chosen != nil {
                c.title = sub == nil ? "Looking for your subject…" : "Your subject is set"
                c.sub = sub == nil ? "Point the camera back at what you tapped." : "Hold steady and I'll plan framings around it."
                c.tag = "Your pick"; c.tagStyle = 1
            } else {
                c.title = snap.category == .portrait ? "Subject found" : "\(snap.category.label) scene"
                c.sub = sub != nil && sub!.kind == .object ? "I can see your subject. Tap anything to choose a different one." : "Hold steady and I'll plan the best framings. Tap to choose a subject."
                c.tag = snap.category.label; c.tagStyle = 0
            }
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
        var planSnap = snap
        if chosen == .person, let p = chosenPerson {
            planSnap.person = p
            if p.box.h > 0.16 { planSnap.category = .portrait }
        } else if chosen == .object, let b = chosenBox {
            planSnap.person = nil
            planSnap.salient = b
            if planSnap.category == .portrait { planSnap.category = .object }
        }
        var summary = planSnap.summary()
        if chosen != nil, let b = chosenBox {
            summary["user_selected_subject"] = ["kind": chosen == .person ? "person" : "object",
                                                "box": ["x": b.x, "y": b.y, "w": b.w, "h": b.h]] as [String: Any]
        }
        summary["night"] = night
        summary["flash"] = flash.rawValue
        summary["flash_will_fire"] = flashWillFire
        let fallbackSnap = planSnap
        snapSubject = coachSubject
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
                        plan.note = "Couldn't use Claude: \(error.localizedDescription). Showing on-device suggestions."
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
                           targetZoom: snapToLens(min(Double(camera.maxDisplayZoom), max(1, snapZoom / crop.w))))
        if let s0 = snapSubject {
            g.subjectKind = s0.kind
            let a = s0.anchor
            if s0.head != nil { g.anchorRel = CGPoint(x: (a.x - s0.box.x) / max(0.01, s0.box.w), y: (a.y - s0.box.y) / max(0.01, s0.box.h)) }
            g.target = CGPoint(x: (a.x - crop.x) / crop.w, y: (a.y - crop.y) / crop.h)
            g.targetSize = (s0.kind == .person ? s0.box.h : max(s0.box.w, s0.box.h)) / crop.h
        } else {
            g.regionMode = true
            track(crop)
        }
        guide = g
        mode = .guide
        locked = false
        prevFilter = nil
        markerFilter.reset()
        lockCandidateSince = nil
        outlierFrames = 0
        stopAutoShoot(resetCancel: true)
        startHaptics()
        let how = g.regionMode ? "Slowly turn the phone until the ring sits on the crosshair."
            : "Keep the phone where it is and turn your wrist until the two rings meet."
        show(toast: option.tip.isEmpty ? how : "\(option.tip) \(how)")
    }

    /// Prefer real lens zooms (1×, 2×, telephoto) when the plan is close to one: sharper photos.
    private func snapToLens(_ z: Double) -> Double {
        for stop in zoomChips where stop >= 1 {
            if abs(z - stop) / stop < 0.12 { return stop }
        }
        return z
    }

    /// Light taps that speed up as the marker nears the target ring.
    private func startHaptics() {
        hapticTask?.cancel()
        hapticTask = Task { @MainActor [weak self] in
            let gen = UIImpactFeedbackGenerator(style: .light)
            gen.prepare()
            while !Task.isCancelled {
                guard let self, self.mode == .guide else { return }
                guard AppSettings.haptics, let g = self.guide, g.phase == .aim, !self.locked, g.moving != nil else {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    continue
                }
                let d = g.distance
                let far = min(1, max(0, (d - 0.07) / 0.35))
                gen.impactOccurred(intensity: CGFloat(1 - far) * 0.6 + 0.35)
                try? await Task.sleep(nanoseconds: UInt64((0.12 + far * 0.8) * 1_000_000_000))
            }
        }
    }

    private func trackedUpdate(_ r: NRect, _ conf: Double) {
        if trackingSubject {
            if conf > 0.25 {
                chosenBox = r
                lastChosenBox = r
            } else {
                chosenBox = nil
            }
            return
        }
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
                    g.zoomChangedAt = now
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
                let m = markerFilter.filter(CGPoint(x: r.cx, y: r.cy), now)
                g.moving = m
                g.lastSeen = now
                d = hypot(m.x - 0.5, (m.y - 0.5) * 4 / 3)
                if d < 0.06 {
                    g.zoomedIn = true
                    track(nil)
                    let z = snapToLens(min(Double(camera.maxDisplayZoom), max(1, zoom / max(r.w * AppSettings.framingRoom, 1 / AppSettings.maxComposeZoom))))
                    zoom = z
                    camera.setZoom(CGFloat(z), ramp: true)
                    g.zoomChangedAt = now
                }
            } else {
                g.moving = nil
                markerFilter.reset()
            }
        } else if let sub = coachSubject, sub.kind == g.subjectKind {
            var a = CGPoint(x: sub.box.cx, y: sub.box.cy)
            if let rel = g.anchorRel { a = sub.head ?? CGPoint(x: sub.box.x + rel.x * sub.box.w, y: sub.box.y + rel.y * sub.box.h) }
            // Smooth the marker. A one-frame leap (another person, a bad pose) is ignored for up to
            // two frames; a real move is followed. Jitter at rest is filtered out by the One Euro filter.
            if let m = g.moving, now.timeIntervalSince(g.lastSeen) < 0.8 {
                if hypot(a.x - m.x, a.y - m.y) > 0.22 && outlierFrames < 2 {
                    outlierFrames += 1
                    a = m
                } else {
                    if outlierFrames > 0 && hypot(a.x - m.x, a.y - m.y) > 0.22 { markerFilter.reset() }
                    outlierFrames = 0
                    a = markerFilter.filter(a, now)
                }
            } else {
                markerFilter.reset()
                outlierFrames = 0
                a = markerFilter.filter(a, now)
            }
            g.moving = a
            g.lastSeen = now
            d = hypot(a.x - g.target.x, (a.y - g.target.y) * 4 / 3)
            let size = sub.kind == .person ? sub.box.h : max(sub.box.w, sub.box.h)
            let clipped = sub.box.y < 0.01 || sub.box.y + sub.box.h > 0.99 || sub.box.x < 0.01 || sub.box.x + sub.box.w > 0.99
            if !g.manualZoom, !locked, now.timeIntervalSince(g.aimStarted) > 0.9, now.timeIntervalSince(g.lastZoomFix) > 0.7, size > 0.02 {
                let ratio = g.targetSize / size
                var z = zoom
                if clipped && ratio < 1 { z = zoom * 0.92 }                 // subject cut off: back out
                else if abs(ratio - 1) > 0.12 { z = zoom * pow(ratio, 0.5) }
                z = min(g.targetZoom * 1.1, max(max(1, g.targetZoom * 0.75), z))
                if abs(z - zoom) > 0.03 {
                    zoom = z
                    camera.setZoom(CGFloat(z), ramp: true)
                    g.lastZoomFix = now
                    g.zoomChangedAt = now
                }
            }
        } else if let m = g.moving, now.timeIntervalSince(g.lastSeen) < 0.6 {
            // brief detection gap: keep the last position instead of flickering
            d = hypot(m.x - g.target.x, (m.y - g.target.y) * 4 / 3)
        } else {
            g.moving = nil
        }
        g.distance = d
        guide = g
        let zooming = now.timeIntervalSince(g.zoomChangedAt) < 0.6
        let fresh = (g.regionMode && g.zoomedIn) || now.timeIntervalSince(g.lastSeen) < 0.3
        if zooming {
            unlockSince = nil
            lockCandidateSince = nil
        } else if !locked && d < 0.07 && fresh {
            unlockSince = nil
            if lockCandidateSince == nil { lockCandidateSince = now }
            if let t = lockCandidateSince, now.timeIntervalSince(t) >= 0.3 {
                lockCandidateSince = nil
                lockIn()
            }
        } else if !locked {
            lockCandidateSince = nil
            unlockSince = nil
        } else if locked && d > 0.18 && !(g.regionMode && g.zoomedIn) {
            if unlockSince == nil { unlockSince = now }
            if let t = unlockSince, now.timeIntervalSince(t) > 0.8 { unlockSince = nil; unlock() }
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
        if AppSettings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        startAutoShoot()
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
            show(toast: AppSettings.autoShoot > 0 && !autoShotCancelled ? "Locked in. Hold still, Alpha will take it." : "Locked in. Press the shutter.")
        }
    }

    private func unlock() {
        locked = false
        stopAutoShoot(resetCancel: true)
        if mode == .guide { show(toast: "Lost the framing. Find the ring again.") }
    }

    func switchComposition() {
        hapticTask?.cancel()
        guard plan != nil else { return }
        unlockSince = nil
        locked = false
        stopAutoShoot(resetCancel: true)
        stopRegionTracking()
        guide = nil
        showOptions()
    }

    // MARK: auto-shoot

    /// After a lock, wait a moment, then count down and take the photo by itself.
    /// The countdown pauses on a brief wobble and restarts if the framing is lost for 0.3 s.
    private func startAutoShoot() {
        autoShootTask?.cancel()
        autoShotProgress = nil
        let secs = AppSettings.autoShoot
        guard secs > 0, !autoShotCancelled else { return }
        let settle = 0.4
        autoShootTask = Task { @MainActor [weak self] in
            let tick = UIImpactFeedbackGenerator(style: .rigid)
            tick.prepare()
            var elapsed = 0.0
            var bad = 0.0
            var last = Date()
            var shownRemaining = -1
            while !Task.isCancelled {
                guard let self, self.mode == .guide, self.locked, !self.autoShotCancelled else { return }
                let now = Date()
                let dt = min(0.2, now.timeIntervalSince(last))
                last = now
                if self.autoShotReady(now) {
                    bad = 0
                    elapsed += dt
                } else {
                    bad += dt
                    if bad > 0.3 { elapsed = 0 }
                }
                if elapsed <= settle {
                    if self.autoShotProgress != nil { self.autoShotProgress = nil }
                    shownRemaining = -1
                } else {
                    let p = min(1, (elapsed - settle) / secs)
                    self.autoShotProgress = p
                    let remaining = max(1, Int(ceil(secs * (1 - p))))
                    if remaining != shownRemaining {
                        shownRemaining = remaining
                        self.autoShotRemaining = remaining
                        if AppSettings.haptics { tick.impactOccurred(intensity: 0.7) }
                    }
                    if p >= 1 {
                        self.autoShotProgress = nil
                        self.autoShootTask = nil
                        self.shutter()
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    private func autoShotReady(_ now: Date) -> Bool {
        guard let g = guide, g.phase == .aim else { return false }
        guard !saving, !steadying, editor == nil, !showSettings, !showAlbum, shotPreview == nil else { return false }
        guard now.timeIntervalSince(g.zoomChangedAt) > 0.6 else { return false }
        if hasMotion && rotRate > 0.6 { return false }                 // phone still swinging
        if g.regionMode && g.zoomedIn { return true }
        return g.distance < 0.11 && now.timeIntervalSince(g.lastSeen) < 0.4
    }

    private func stopAutoShoot(resetCancel: Bool) {
        autoShootTask?.cancel()
        autoShootTask = nil
        autoShotProgress = nil
        if resetCancel { autoShotCancelled = false }
    }

    /// Tapped the countdown: don't auto-shoot this composition, the shutter is yours.
    func cancelAutoShot() {
        autoShotCancelled = true
        stopAutoShoot(resetCancel: false)
        show(toast: "Auto-shoot paused for this shot. Press the shutter when you're ready.")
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
        stopAutoShoot(resetCancel: false)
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
                let retouch = AppSettings.retouchNew
                DispatchQueue.global(qos: .userInitiated).async {
                    let out = PhotoPipeline.process(data: data, filterId: fid, amount: amt, crop: nil, retouch: retouch)
                    DispatchQueue.main.async {
                        Task { @MainActor in
                            do {
                                if let edited = out.data {
                                    try await PhotoPipeline.save(edited: fid == "original" ? nil : edited,
                                                                 original: (fid == "original" || AppSettings.keepOriginal) ? data : nil)
                                }
                                self.lastThumb = out.thumb
                                let item = AlbumStore.shared.add(original: data, thumb: out.thumb, filterId: fid, amount: amt, why: why, retouch: retouch, source: "camera")
                                self.albumVersion += 1
                                self.lastShot = EditorSession(data: data, source: .capture, filterId: fid, amount: amt, plan: planCopy, why: why, retouch: retouch, albumId: item.id)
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
        showAlbum = true
    }

    func editorSession(for item: AlbumItem) -> EditorSession? {
        guard let data = AlbumStore.shared.original(item) else { return nil }
        return EditorSession(data: data, source: item.source == "library" ? .library : .capture, filterId: item.filterId,
                             amount: item.amount, crop: item.crop, why: item.why, retouch: item.retouch, albumId: item.id)
    }

    func openLibraryPhoto(_ data: Data) {
        editor = EditorSession(data: data, source: .library, filterId: "original", amount: 1)
    }
}

/// Full-resolution processing and saving.
enum PhotoPipeline {
    struct Output { var data: Data?; var thumb: UIImage?; var preview: UIImage? }

    static func process(data: Data, filterId: String, amount: Double, crop: NRect?, retouch: Bool = false) -> Output {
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
        if retouch { img = r.retouch(img) }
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
