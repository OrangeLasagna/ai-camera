import Foundation

struct ShotOption: Identifiable {
    let id = UUID()
    var title: String
    var shot: String
    var rule: String
    var box: NRect
    var cameraHeight: String
    var tilt: String
    var tip: String
    var why: String

    /// 3:4 crop window around the box, with breathing room and a zoom cap from the framing style.
    var crop: NRect {
        let k = min(1, max(1 / AppSettings.maxComposeZoom, max(box.w, box.h) * AppSettings.framingRoom))
        return NRect.crop(cx: box.cx, cy: box.cy, k: k)
    }

    var ruleName: String {
        ["thirds_left": "Left third", "thirds_right": "Right third", "center": "Centred", "golden": "Golden ratio", "symmetry": "Symmetry",
         "leading_lines": "Leading lines", "low_horizon": "Low horizon", "high_horizon": "High horizon", "frame_within_frame": "Frame in frame"][rule] ?? rule
    }
}

struct ShotPlan {
    var category: String
    var subject: String
    var light: String
    var distanceAction: String
    var distanceMeters: Double
    var distanceTip: String
    var options: [ShotOption]
    var best: Int
    var filterId: String
    var filterStrength: Double
    var filterWhy: String
    var fromClaude: Bool
    var note: String = ""
}

enum PlannerError: LocalizedError {
    case http(Int, String)
    case noPlan
    var errorDescription: String? {
        switch self {
        case .http(let code, let msg): return Planner.friendly(code: code, message: msg)
        case .noPlan: return "Claude's answer came back incomplete"
        }
    }
}

/// The outcome of the most recent Claude call, shown in Settings.
enum ClaudeStatus {
    private static let d = UserDefaults.standard
    static func record(ok: Bool, message: String, seconds: Double, attempts: Int) {
        d.set(ok, forKey: "cs.ok"); d.set(message, forKey: "cs.msg"); d.set(Date(), forKey: "cs.date")
        d.set(seconds, forKey: "cs.secs"); d.set(attempts, forKey: "cs.attempts")
    }
    static var summary: String {
        guard let date = d.object(forKey: "cs.date") as? Date else { return "No analyses yet" }
        let t = DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
        let tries = d.integer(forKey: "cs.attempts")
        let retry = tries > 1 ? " after \(tries) tries" : ""
        if d.bool(forKey: "cs.ok") { return String(format: "✓ Worked at %@ in %.1f s%@", t, d.double(forKey: "cs.secs"), retry) }
        return "✗ Failed at \(t)\(retry): \(d.string(forKey: "cs.msg") ?? "unknown error")"
    }
}

enum Planner {
    static let system = """
    You are Alpha, an expert photographer standing next to the user, inside their iPhone camera app.
    You see one live frame from the camera (portrait 3:4). Plan how to shoot this scene.
    Prefer natural, slightly wider framings that keep some environment: never zoom in more than needed, keep boxes at least 0.4 wide (no more than 2.5x zoom), and when there are several options make at least one of them close to the full frame.
    If the context has user_selected_subject, that is the subject the user tapped: build every composition around it (thirds, lead room and headroom relative to it), even if other people or objects are more prominent.
    Return 1 to 4 genuinely different compositions (only as many as are truly good; two strong options beat four weak ones) that the user can reach from roughly where they stand by turning the phone, changing camera height and zooming in.
    Each composition box is in normalised image coordinates (0 to 1, origin top-left) and outlines exactly what the final photo should contain. The image itself is 3:4, so a box with equal w and h fractions is already a 3:4 photo; the app expands each box to that shape around its centre, so keep w and h roughly equal. Boxes may extend slightly beyond the frame (down to -0.15 or up to 1.15) when the user should turn the phone toward that side.
    Composition rules: rule of thirds with lead room in the direction the subject faces or moves; comfortable headroom; never crop at joints (ankles, knees, wrists, elbows); keep full-body shots with feet in frame; for people prefer the classic portrait cuts: full body, 9/10 body (cut at mid-calf, which lengthens the legs), 7/10 body (cut at mid-thigh, outfit plus face) and half body (cut at the waist, intimate); a seated person by a window suits 9/10 at about 1.8x on a third or half body at about 2.4x centred; keep horizons level and on a third; use leading lines, symmetry and frames-within-frames that exist in the scene; avoid poles or signs growing out of heads; give food a hero angle (45 degrees for drinks and tall dishes, overhead for flat plates); for landscapes give the sky or foreground the larger share depending on which is more interesting.
    Pick exactly one filter id from the catalogue that best suits subject, light and mood.
    All text fields: plain friendly English, short (under 20 words), specific to what you see. The filter "why" names the subject and what the filter does for it, e.g. "Soft glow for the long-haired woman in the beige fluffy coat, keeping detail with a retro digicam feel.", "Soft light and faint colour grain for the short-haired woman thinking by the window, for an old-phone feel.", "Soft glow for the girl in glasses, keeping detail with a retro digital texture."
    Filter taste: CCD Glow is the go-to for most daytime portraits, including bright outdoor ones; Phone 2013 suits quiet, moody window light; Portrait 400 suits warm, golden light on skin; Cine 800T suits night and neon.
    Composition titles use the cut and the rule, e.g. "7/10 body, right third", "Half body, centred", "9/10 body, left third".
    If the context says night is true: frame around the light sources (signs, lamps, windows) and avoid large empty dark areas; for a close portrait with flash_will_fire, choose CCD Glow for the classic digicam flash look; for city lights and neon without flash, choose Cine 800T; for candle or warm lamp light, choose Portrait 400 or Café Warm; mention holding still in the tips.
    """

    static let photoMode = """

    IMPORTANT: this photo has already been taken, so the user can no longer move. Every option is a crop of this photo: keep every box inside 0 to 1 and at least a third of the frame wide; use distance action "ok"; make camera_height "eye", tilt "level" and tip an empty string. Boxes keep the photo's own aspect ratio (equal w and h fractions). Include the full photo as an option only if it is genuinely the best framing.
    """

    private static var tool: [String: Any] {
        let ids = FilterLibrary.all.map { $0.id }.filter { $0 != "original" }
        func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
        func en(_ v: [String]) -> [String: Any] { ["type": "string", "enum": v] }
        let number: [String: Any] = ["type": "number"]
        let boxProps: [String: Any] = ["x": number, "y": number, "w": number, "h": number]
        let box: [String: Any] = ["type": "object", "properties": boxProps, "required": ["x", "y", "w", "h"]]
        var optionProps: [String: Any] = [:]
        optionProps["title"] = str("e.g. \"7/10 body, right third\"")
        optionProps["shot"] = en(["full_body", "nine_tenths", "seven_tenths", "half_body", "close_up", "wide", "overhead", "detail"])
        optionProps["rule"] = en(["thirds_left", "thirds_right", "center", "golden", "symmetry", "leading_lines", "low_horizon", "high_horizon", "frame_within_frame"])
        optionProps["box"] = box
        optionProps["camera_height"] = en(["eye", "chest", "waist", "low", "high", "overhead"])
        optionProps["tilt"] = en(["level", "up", "down"])
        optionProps["tip"] = str("how to hold the phone")
        optionProps["why"] = str("why this composition works")
        let option: [String: Any] = ["type": "object", "properties": optionProps,
                                     "required": ["title", "shot", "rule", "box", "camera_height", "tilt", "tip", "why"]]
        let sceneProps: [String: Any] = ["category": en(["portrait", "food", "landscape", "architecture", "street", "pet", "interior", "object"]),
                                         "subject": str("short description of the main subject"), "light": str("short description of the light")]
        let scene: [String: Any] = ["type": "object", "properties": sceneProps, "required": ["category", "subject", "light"]]
        let distProps: [String: Any] = ["action": en(["ok", "step_back", "step_closer"]), "meters": number, "tip": str("one short tip")]
        let distance: [String: Any] = ["type": "object", "properties": distProps, "required": ["action", "meters", "tip"]]
        let options: [String: Any] = ["type": "array", "minItems": 1, "maxItems": 4, "items": option]
        let best: [String: Any] = ["type": "integer", "description": "index of the recommended option"]
        let strength: [String: Any] = ["type": "number", "description": "0.5 to 1"]
        let filterProps: [String: Any] = ["id": en(ids), "strength": strength, "why": str("one sentence naming the subject")]
        let filter: [String: Any] = ["type": "object", "properties": filterProps, "required": ["id", "strength", "why"]]
        let props: [String: Any] = ["scene": scene, "distance": distance, "options": options, "best": best, "filter": filter]
        let schema: [String: Any] = ["type": "object", "properties": props, "required": ["scene", "distance", "options", "best", "filter"]]
        return ["name": "shot_plan", "description": "Return the composition plan for this frame.", "input_schema": schema]
    }

    static func planWithClaude(jpeg: Data, context: [String: Any], photoMode: Bool = false) async throws -> ShotPlan {
        let catalogue = FilterLibrary.all.filter { $0.id != "original" }.map { "- \($0.id) (\($0.name)): \($0.look)" }.joined(separator: "\n")
        let ctxData = (try? JSONSerialization.data(withJSONObject: context, options: [.sortedKeys])) ?? Data()
        let ctx = String(data: ctxData, encoding: .utf8) ?? "{}"
        let text = "On-device detections for this frame (boxes normalised, may be imperfect):\n\(ctx)\n\nFilter catalogue:\n\(catalogue)\n\nCall shot_plan with your plan."
        let source: [String: String] = ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
        let imagePart: [String: Any] = ["type": "image", "source": source]
        let textPart: [String: Any] = ["type": "text", "text": text]
        let message: [String: Any] = ["role": "user", "content": [imagePart, textPart]]
        let toolChoice: [String: String] = ["type": "tool", "name": "shot_plan"]
        var body: [String: Any] = [:]
        body["model"] = AppSettings.model
        body["max_tokens"] = 2500
        body["system"] = photoMode ? system + photoMode_ : system
        body["tools"] = [tool]
        body["tool_choice"] = toolChoice
        body["messages"] = [message]
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(AppSettings.apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        // Up to 3 tries for temporary problems (patchy mobile data, Claude briefly busy).
        let started = Date()
        var attempt = 0
        var lastError: Error = PlannerError.noPlan
        while attempt < 3 {
            attempt += 1
            if Task.isCancelled { throw CancellationError() }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                if let usage = json["usage"] as? [String: Any] {
                    let input = (usage["input_tokens"] as? Int ?? 0) + (usage["cache_creation_input_tokens"] as? Int ?? 0) + (usage["cache_read_input_tokens"] as? Int ?? 0)
                    Spend.add(inputTokens: input, outputTokens: usage["output_tokens"] as? Int ?? 0)
                }
                let http = resp as? HTTPURLResponse
                let code = http?.statusCode ?? 0
                guard code == 200 else {
                    let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
                    lastError = PlannerError.http(code, msg)
                    if [408, 429, 500, 502, 503, 504, 529].contains(code), attempt < 3 {
                        let wait = Double(http?.value(forHTTPHeaderField: "retry-after") ?? "") ?? 1.2 * Double(attempt)
                        try await Task.sleep(nanoseconds: UInt64(min(wait, 6) * 1_000_000_000))
                        continue
                    }
                    break
                }
                guard let content = json["content"] as? [[String: Any]],
                      let input = content.first(where: { ($0["type"] as? String) == "tool_use" })?["input"] as? [String: Any],
                      input["options"] != nil else {
                    lastError = PlannerError.noPlan
                    if attempt < 3 { continue }
                    break
                }
                ClaudeStatus.record(ok: true, message: "", seconds: Date().timeIntervalSince(started), attempts: attempt)
                return parse(input)
            } catch let e as URLError {
                lastError = e
                let retryable: [URLError.Code] = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]
                if retryable.contains(e.code), attempt < 3, Date().timeIntervalSince(started) < 50 {
                    try await Task.sleep(nanoseconds: 800_000_000)
                    continue
                }
                break
            }
        }
        let msg = friendly(lastError)
        ClaudeStatus.record(ok: false, message: msg, seconds: Date().timeIntervalSince(started), attempts: attempt)
        throw PlannerError.http(0, msg)
    }

    /// Plain-English reasons for the most common failures.
    static func friendly(code: Int, message: String) -> String {
        let m = message.lowercased()
        switch code {
        case 0: return message
        case 401: return "Your Claude key was rejected. Check it in Settings"
        case 400 where m.contains("credit"): return "Your API credit has run out. Top up in the Claude Console"
        case 403: return "This key isn't allowed to use this model"
        case 404: return "The selected model isn't available to your key"
        case 413: return "The photo was too large to send"
        case 429: return "Too many requests right now. Wait a moment and try again"
        case 500, 502, 503, 504: return "Claude had a temporary server problem"
        case 529: return "Claude is busy right now. Try again in a moment"
        default: return message
        }
    }

    static func friendly(_ e: Error) -> String {
        if let u = e as? URLError {
            switch u.code {
            case .notConnectedToInternet: return "No internet connection"
            case .timedOut: return "The connection was too slow and timed out"
            case .networkConnectionLost: return "The connection dropped mid-way"
            default: return "Network problem (\(u.code.rawValue))"
            }
        }
        return e.localizedDescription
    }

    private static var photoMode_: String { photoMode }

    static func testKey() async throws {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(AppSettings.apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let msg: [String: String] = ["role": "user", "content": "Reply OK"]
        let body: [String: Any] = ["model": AppSettings.model, "max_tokens": 5, "messages": [msg]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let usage = json["usage"] as? [String: Any] {
            Spend.add(inputTokens: usage["input_tokens"] as? Int ?? 0, outputTokens: usage["output_tokens"] as? Int ?? 0)
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            throw PlannerError.http(code, ((json["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)")
        }
    }

    private static func num(_ v: Any?, _ d: Double) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String, let n = Double(s) { return n }
        return d
    }

    static func parse(_ p: [String: Any]) -> ShotPlan {
        let scene = p["scene"] as? [String: Any] ?? [:]
        let dist = p["distance"] as? [String: Any] ?? [:]
        let filter = p["filter"] as? [String: Any] ?? [:]
        var options: [ShotOption] = []
        for o in (p["options"] as? [[String: Any]] ?? []).prefix(4) {
            let b = o["box"] as? [String: Any] ?? [:]
            let box = NRect(x: num(b["x"], 0), y: num(b["y"], 0), w: min(1.3, max(0.05, num(b["w"], 1))), h: min(1.3, max(0.05, num(b["h"], 1))))
            options.append(ShotOption(title: o["title"] as? String ?? "Option", shot: o["shot"] as? String ?? "wide", rule: o["rule"] as? String ?? "center",
                                      box: box, cameraHeight: o["camera_height"] as? String ?? "chest", tilt: o["tilt"] as? String ?? "level",
                                      tip: o["tip"] as? String ?? "", why: o["why"] as? String ?? ""))
        }
        if options.isEmpty {
            options = [ShotOption(title: "As framed", shot: "wide", rule: "center", box: .full, cameraHeight: "chest", tilt: "level", tip: "Hold steady.", why: "Keeps the whole scene.")]
        }
        var fid = filter["id"] as? String ?? "clean_natural"
        if FilterLibrary.byId(fid).id == "original" { fid = "clean_natural" }
        return ShotPlan(category: scene["category"] as? String ?? "scene", subject: scene["subject"] as? String ?? "the scene",
                        light: scene["light"] as? String ?? "", distanceAction: dist["action"] as? String ?? "ok",
                        distanceMeters: num(dist["meters"], 0), distanceTip: dist["tip"] as? String ?? "",
                        options: options, best: min(options.count - 1, max(0, Int(num(p["best"], 0)))),
                        filterId: fid, filterStrength: min(1, max(0.4, num(filter["strength"], 0.85))),
                        filterWhy: filter["why"] as? String ?? "", fromClaude: true)
    }

    // MARK: on-device fallback

    static func planOnDevice(_ v: VisionSnapshot) -> ShotPlan {
        let cat = v.category
        let pick = FilterLibrary.pick(category: cat, stats: v.stats, labels: v.labels)
        var options: [ShotOption] = []
        func add(_ cx: Double, _ cy: Double, _ k: Double, _ title: String, _ shot: String, _ rule: String, _ why: String,
                 _ tip: String = "Hold the phone at chest height, level.", _ h: String = "chest", _ tilt: String = "level") {
            options.append(ShotOption(title: title, shot: shot, rule: rule, box: NRect(x: cx - k / 2, y: cy - k / 2, w: k, h: k),
                                      cameraHeight: h, tilt: tilt, tip: tip, why: why))
        }
        func clamp(_ x: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, x)) }

        if cat == .portrait, let p = v.person {
            let b = p.box
            let side = p.facing == .right ? "left" : p.facing == .left ? "right" : (b.cx < 0.5 ? "left" : "right")
            let thirdX = side == "left" ? 1.0 / 3.0 : 2.0 / 3.0
            let fracs: [BodyCut: Double] = [.fullBody: 1, .threeQuarter: 0.75, .halfBody: 0.55, .closeUp: 0.3, .face: 0.15]
            let visFrac = fracs[p.cut] ?? 1
            let hb = b.h / visFrac
            func cut(_ frac: Double, _ title: String, _ shot: String, _ rule: String, _ why: String, _ tip: String, _ h: String, _ tilt: String) {
                let k = clamp(frac * hb / 0.87, 1.0 / 3.0, 1)
                let cx = rule == "center" ? b.cx : b.cx + (0.5 - thirdX) * k
                add(cx, b.y - 0.08 * k + k / 2, k, title, shot, rule, why, tip, h, tilt)
            }
            if visFrac >= 0.75 { cut(0.86, "9/10 body, \(side) third", "nine_tenths", "thirds_\(side)", "Cutting at mid-calf lengthens the legs, with space on the side they face.", "Lower the phone to waist height, tilt up slightly.", "waist", "up") }
            if visFrac >= 0.55 { cut(0.62, "7/10 body, \(side) third", "seven_tenths", "thirds_\(side)", "A mid-thigh cut keeps the outfit while the face stays the focus.", "Hold at chest height, level.", "chest", "level") }
            cut(0.47, "Half body, centred", "half_body", "center", "A centred, closer frame feels direct and intimate.", "Hold at eye level.", "eye", "level")
        } else if [SceneCategory.food, .pet, .object].contains(cat) {
            let b = v.mainSubject?.box ?? NRect(x: 0.3, y: 0.35, w: 0.4, h: 0.3)
            let k = clamp(max(b.w, b.h) / 0.62, 0.35, 1)
            add(b.cx, b.cy, k, "Hero, centred", "detail", "center", "Centring the subject makes it the undeniable hero.",
                cat == .food ? "Hold at a 45° angle above the table." : "Get down to its eye level.", cat == .food ? "high" : "low", "down")
            let k2 = clamp(k * 1.25, 0.4, 1)
            add(b.cx + k2 / 6, b.cy - k2 / 12, k2, "Off-centre with space", "wide", "thirds_left", "Negative space around the subject adds calm and context.")
            add(b.cx, b.cy, clamp(k * 0.65, 1.0 / 3.0, 1), "Close detail", "detail", "center", "A tight crop shows texture and detail.",
                cat == .food ? "Shoot straight down for flat plates." : "Move a little closer, keep it sharp.", cat == .food ? "overhead" : "chest", "level")
        } else {
            let sky = v.labels.contains { $0.contains("sky") }
            add(0.5, 0.5, 1, sky ? "Horizon on lower third" : "Wide, balanced", "wide", sky ? "low_horizon" : "center",
                sky ? "Giving the sky two-thirds of the frame emphasises space and light." : "A wide, level frame keeps the whole scene in balance.", "Keep the phone perfectly level.")
            add(0.5, 0.5, 0.82, "Centred symmetry", "wide", "symmetry", "A centred, symmetrical frame suits strong lines and buildings.", "Stand square to the scene, phone level.")
            var c = CGPoint(x: 0.5, y: 0.5)
            if !v.edges.isEmpty {
                let e = v.edges.prefix(30)
                c = CGPoint(x: e.map { $0.x }.reduce(0, +) / CGFloat(e.count), y: e.map { $0.y }.reduce(0, +) / CGFloat(e.count))
            }
            add(clamp(Double(c.x) + 0.1, 0.28, 0.72), clamp(Double(c.y), 0.3, 0.7), 0.6, "Detail on a third", "detail", "thirds_left", "Zooming into the busiest area turns it into a clear subject.")
        }
        var action = "ok", meters = 0.0, tip = ""
        if let p = v.person, let d = p.distance, cat == .portrait {
            if !p.feet && d < 1.6 { action = "step_back"; meters = 2.0 - d; tip = "Give them more space so there are more ways to frame." }
            else if d > 5 { action = "step_closer"; meters = d - 3.5; tip = "Get closer so they stand out from the background." }
        }
        return ShotPlan(category: cat.rawValue, subject: cat.subjectWord, light: "", distanceAction: action, distanceMeters: meters, distanceTip: tip,
                        options: options, best: 0, filterId: pick.id, filterStrength: pick.strength, filterWhy: pick.why, fromClaude: false)
    }
}
