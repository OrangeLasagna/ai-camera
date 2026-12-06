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
    /// Portrait options: the cut and placement. The app computes the exact crop from the pose.
    var cut: PortraitCut? = nil
    var place: Placement? = nil
    /// True once `box` holds an exact crop (computed on device), used as-is.
    var exact = false

    /// 3:4 crop window around the box, with breathing room and a zoom cap from the framing style.
    var crop: NRect {
        if exact { return box }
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
    /// Creative exposure Alpha applies while composing (EV, -1...1) and why.
    var exposureBias: Double = 0
    var exposureWhy: String = ""
    /// Pose ideas for the person (empty when there's no person).
    var poses: [PoseIdea] = []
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
    You are Alpha, an expert portrait and travel photographer standing next to the user, inside their iPhone camera app.
    You see one live frame from the camera (portrait 3:4) plus on-device detections. Plan how to shoot this scene, in the style of the best Chinese social-media photographers (Xiaohongshu): clean, flattering, subject-first, with the setting telling the story.

    PEOPLE (context has "person"): every option is a portrait cut plus a placement. Use only cuts listed in context "feasible_cuts" (each with the zoom it needs from here); the app computes the exact crop from the body pose, so you only choose, you don't draw. Cuts: seven_tenths (to mid-thigh: outfit plus face, the default, usually 1.5-2.1x), nine_tenths (to mid-calf: lengthens the legs, about 1.4x), full_body (head to toe with a little floor, about 1.1-1.2x, when the outfit or the place matters), half_body (to the waist, intimate, about 2.4x), close_up (chest up, for faces and details). Placement: "left" or "right" puts the person on that third with the interesting side of the scene (posters, window light, depth of a wall or street, the direction they face or look) filling the other two thirds; "center" for symmetry, a plain or dark background, a doorway, or when there is only one good option. Prefer the side the person already stands on, so the user turns the phone the least. Eyes always sit near the upper third line; the app handles headroom.
    Give 1 to 4 options, only as many as are genuinely good: usually 2 (for example seven_tenths on a third plus nine_tenths or full_body on the same third). In dim rooms or at night give 1 strong option, usually seven_tenths centred. Set best to the strongest. For a seated person by a table or window, seven_tenths or half_body on a third shows them with their drink or the view.
    Fill "box" with an approximate outline of the crop anyway (normalised 0-1, origin top-left, equal w and h).

    OTHER SUBJECTS (no person): set cut to "none" and placement to the side the subject sits on in the final photo. The box (normalised 0-1, origin top-left, equal w and h because the app keeps the 3:4 shape) outlines exactly what the final photo should contain; never tighter than 0.4 wide (2.5x zoom); boxes may extend to -0.15 or 1.15 when the user should turn toward that side. Rule of thirds, level horizons on a third, leading lines, frames-within-frames, no poles growing out of things; food at 45 degrees for drinks and tall dishes, overhead for flat plates.
    If the context has user_selected_subject, build every option around that subject.

    FILTER: pick exactly one id from the catalogue (never "original"). Taste, matching Doka's picks:
    - Daytime portraits outdoors, sunny or overcast: a CCD look. ccd_cool for cool, clean, airy scenes, pastel or pink outfits, grey walls, blue sky, shade; ccd_glow for warm sun, golden skin, soft glowing highlights.
    - Indoor daylight portraits (cafe, home, window light): phone_2013, a soft old-phone look with gentle diffusion and fine grain.
    - Dim rooms, evening and night with a person (no flash): night_natural, which keeps the shadows deep and the lamps warm while lifting the face; never wash a dark scene out.
    - Night with flash on a close person: ccd_glow for the digicam flash look.
    - City night, neon and street lights without a person: film_tungsten.
    - Warm golden-hour light on skin: film_portrait. Food and drinks: clean_cafe. Landscapes and architecture in good light: clean_crisp or film_fresh.
    Never choose black and white.
    The filter "why" names the subject and what the filter does, e.g. "Cool thin haze and soft grain for the woman in the pink knit, a millennium digicam feel."

    EXPOSURE: choose a creative exposure bias from -1.0 to 1.0 (EV) that the app applies while composing, on top of auto-exposure: about -0.7 to -0.3 for moody cafés, restaurants, bars and dim interiors where darkness is part of the mood (keep lamps and faces readable); about +0.3 to +0.7 for a backlit person or a face in shade against bright sky; about +0.3 for beaches, snow and airy pastel scenes; 0 when auto-exposure is right. At night never go above +0.3. "why" is one short phrase, e.g. "keeps the café moody".

    POSES (only when there is a person, otherwise an empty list): pick 3 to 5 pose ids from the pose catalogue that suit this person, what they're doing (standing, sitting, holding a drink) and the spot (railing, wall, window, table, sun, street), ordered best first, starting with easy natural ones. Each tip is under 10 words, specific to the scene, e.g. "Rest your arm on the red railing, look at the lake".

    TEXT: plain friendly English, short (under 20 words), specific to what you see. Titles combine cut and placement, e.g. "7/10 body, left third", "9/10 body, centred". The option "why" says what the composition achieves, e.g. "The blue scarf becomes the clear focal point with the window light behind her."
    If night is true: hold-still tips; frame around the light sources; avoid big empty dark areas.
    Reply only with the JSON object described by the schema.
    """

    static let photoMode = """

    IMPORTANT: this photo has already been taken, so the user can no longer move. Every option is a crop of this photo: keep every box inside 0 to 1 and at least a third of the frame wide; use distance action "ok"; make camera_height "eye", tilt "level" and tip an empty string. Boxes keep the photo's own aspect ratio (equal w and h fractions). Include the full photo as an option only if it is genuinely the best framing.
    """

    /// JSON schema for structured outputs (every object closed, every field required).
    static var schema: [String: Any] {
        let ids = FilterLibrary.all.map { $0.id }.filter { $0 != "original" }
        func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
        func en(_ v: [String], _ d: String = "") -> [String: Any] { d.isEmpty ? ["type": "string", "enum": v] : ["type": "string", "enum": v, "description": d] }
        func obj(_ props: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": props, "required": Array(props.keys).sorted(), "additionalProperties": false]
        }
        let number: [String: Any] = ["type": "number"]
        let box = obj(["x": number, "y": number, "w": number, "h": number])
        var optionProps: [String: Any] = [:]
        optionProps["title"] = str("e.g. 7/10 body, left third")
        optionProps["cut"] = en(PortraitCut.allCases.map { $0.rawValue } + ["none"], "portrait cut from feasible_cuts, or none when there is no person")
        optionProps["placement"] = en(["left", "center", "right"])
        optionProps["box"] = box
        optionProps["camera_height"] = en(["eye", "chest", "waist", "low", "high", "overhead"])
        optionProps["tilt"] = en(["level", "up", "down"])
        optionProps["tip"] = str("how to hold the phone, short")
        optionProps["why"] = str("why this composition works, short")
        let option = obj(optionProps)
        let scene = obj(["category": en(["portrait", "food", "landscape", "architecture", "street", "pet", "interior", "object"]),
                         "subject": str("short description of the main subject"), "light": str("short description of the light")])
        let distance = obj(["action": en(["ok", "step_back", "step_closer"]), "meters": number, "tip": str("one short tip")])
        let options: [String: Any] = ["type": "array", "items": option, "description": "1 to 4 options"]
        let best: [String: Any] = ["type": "integer", "description": "index of the recommended option"]
        let filter = obj(["id": en(ids), "strength": ["type": "number", "description": "0.5 to 1"] as [String: Any], "why": str("one sentence naming the subject")])
        let exposure = obj(["bias": ["type": "number", "description": "-1.0 to 1.0 EV"] as [String: Any], "why": str("short phrase")])
        let pose = obj(["id": en(PoseLibrary.ids), "tip": str("under 10 words, specific to this scene")])
        let poses: [String: Any] = ["type": "array", "items": pose, "description": "3 to 5 poses, or empty when there is no person"]
        return obj(["scene": scene, "distance": distance, "options": options, "best": best, "filter": filter, "exposure": exposure, "poses": poses])
    }

    /// The Messages API request body (structured JSON output; no forced tool use, which Sonnet/Opus 5.5 reject).
    static func requestBody(jpeg: Data, context: [String: Any], photoMode: Bool = false) -> [String: Any] {
        let catalogue = FilterLibrary.all.filter { $0.id != "original" }.map { "- \($0.id) (\($0.name)): \($0.look)" }.joined(separator: "\n")
        let ctxData = (try? JSONSerialization.data(withJSONObject: context, options: [.sortedKeys])) ?? Data()
        let ctx = String(data: ctxData, encoding: .utf8) ?? "{}"
        let poseList = PoseLibrary.all.map { "- \($0.id): \($0.name)" }.joined(separator: "\n")
        let text = "On-device detections for this frame (boxes normalised, may be imperfect):\n\(ctx)\n\nFilter catalogue:\n\(catalogue)\n\nPose catalogue:\n\(poseList)\n\nReply with the plan as JSON."
        let source: [String: String] = ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
        let imagePart: [String: Any] = ["type": "image", "source": source]
        let textPart: [String: Any] = ["type": "text", "text": text]
        let message: [String: Any] = ["role": "user", "content": [imagePart, textPart]]
        var body: [String: Any] = [:]
        body["model"] = AppSettings.model
        body["max_tokens"] = 4000
        body["system"] = photoMode ? system + photoMode_ : system
        body["output_config"] = ["format": ["type": "json_schema", "schema": schema] as [String: Any]]
        body["messages"] = [message]
        return body
    }

    static func planWithClaude(jpeg: Data, context: [String: Any], photoMode: Bool = false) async throws -> ShotPlan {
        let body = requestBody(jpeg: jpeg, context: context, photoMode: photoMode)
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
                guard let input = extractJSON(json), input["options"] != nil else {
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

    /// The plan is the JSON text block (structured output). Tolerates stray text around it.
    static func extractJSON(_ json: [String: Any]) -> [String: Any]? {
        guard let content = json["content"] as? [[String: Any]] else { return nil }
        for block in content {
            if (block["type"] as? String) == "tool_use", let input = block["input"] as? [String: Any] { return input }
            guard (block["type"] as? String) == "text", var t = block["text"] as? String else { continue }
            if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") { t = String(t[a...b]) }
            if let d = t.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return obj }
        }
        return nil
    }

    static func testKey() async throws {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(AppSettings.apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        // Uses the same structured-output request style as composing, so a pass means composing works.
        let msg: [String: String] = ["role": "user", "content": "Reply with ok set to true."]
        let schema: [String: Any] = ["type": "object", "properties": ["ok": ["type": "boolean"]], "required": ["ok"], "additionalProperties": false]
        let body: [String: Any] = ["model": AppSettings.model, "max_tokens": 200, "messages": [msg],
                                   "output_config": ["format": ["type": "json_schema", "schema": schema] as [String: Any]]]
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
        guard extractJSON(json)?["ok"] != nil else { throw PlannerError.noPlan }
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
            let cut = PortraitCut(rawValue: (o["cut"] as? String ?? "none").lowercased())
            let place = Placement(rawValue: (o["placement"] as? String ?? "center").lowercased()) ?? .center
            let rule = place == .center ? "center" : "thirds_\(place.rawValue)"
            var opt = ShotOption(title: o["title"] as? String ?? "Option", shot: cut?.rawValue ?? "wide", rule: rule,
                                 box: box, cameraHeight: (o["camera_height"] as? String ?? "chest").lowercased(), tilt: (o["tilt"] as? String ?? "level").lowercased(),
                                 tip: o["tip"] as? String ?? "", why: o["why"] as? String ?? "")
            opt.cut = cut
            opt.place = place
            options.append(opt)
        }
        if options.isEmpty {
            options = [ShotOption(title: "As framed", shot: "wide", rule: "center", box: .full, cameraHeight: "chest", tilt: "level", tip: "Hold steady.", why: "Keeps the whole scene.")]
        }
        var fid = (filter["id"] as? String ?? "clean_natural").lowercased()
        if FilterLibrary.byId(fid).id == "original" { fid = "clean_natural" }
        let exp = p["exposure"] as? [String: Any] ?? [:]
        var poseIdeas: [PoseIdea] = []
        for item in (p["poses"] as? [[String: Any]] ?? []).prefix(5) {
            let id = (item["id"] as? String ?? "").lowercased()
            guard PoseLibrary.ids.contains(id), !poseIdeas.contains(where: { $0.id == id }) else { continue }
            let tip = (item["tip"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            poseIdeas.append(PoseIdea(id: id, tip: tip.isEmpty ? PoseLibrary.byId(id).tip : tip))
        }
        var plan = ShotPlan(category: scene["category"] as? String ?? "scene", subject: scene["subject"] as? String ?? "the scene",
                        light: scene["light"] as? String ?? "", distanceAction: dist["action"] as? String ?? "ok",
                        distanceMeters: num(dist["meters"], 0), distanceTip: dist["tip"] as? String ?? "",
                        options: options, best: min(options.count - 1, max(0, Int(num(p["best"], 0)))),
                        filterId: fid, filterStrength: min(1, max(0.4, num(filter["strength"], 0.85))),
                        filterWhy: filter["why"] as? String ?? "", fromClaude: true)
        plan.exposureBias = min(1, max(-1, num(exp["bias"], 0)))
        plan.exposureWhy = exp["why"] as? String ?? ""
        plan.poses = poseIdeas
        return plan
    }

    // MARK: on-device fallback

    /// Turn portrait options (cut + placement) into exact crops from the body pose, the way Doka frames:
    /// eyes on the upper third, cut between joints, subject on a third. Options whose cut can't be done
    /// from here are swapped for the nearest cut that can.
    static func resolve(_ plan: inout ShotPlan, person: PersonInfo?, zoom: Double, maxZoom: Double, lensStops: [Double]) {
        guard let p = person, let l = p.lines, let head = p.head else { return }
        let feas = FramingEngine.feasible(l, currentZoom: zoom, maxZoom: maxZoom).map { $0.0 }
        guard !feas.isEmpty else { return }
        let order = PortraitCut.allCases
        var seen = Set<String>()
        var out: [ShotOption] = []
        for var o in plan.options {
            guard var cut = o.cut else { out.append(o); continue }
            if !feas.contains(cut), let i = order.firstIndex(of: cut) {
                cut = feas.min(by: { abs(order.firstIndex(of: $0)! - i) < abs(order.firstIndex(of: $1)! - i) }) ?? cut
            }
            let place = o.place ?? .center
            let key = cut.rawValue + place.rawValue
            if seen.contains(key) { continue }
            seen.insert(key)
            let f = FramingEngine.portrait(l, head: head, cut: cut, place: place, zoom: zoom, maxZoom: maxZoom, lensStops: lensStops)
            o.cut = cut
            o.box = f.crop
            o.exact = true
            o.shot = cut.rawValue
            if !o.title.lowercased().contains(cut.name.lowercased().prefix(3)) { o.title = "\(cut.name), \(place.name.lowercased())" }
            out.append(o)
        }
        if !out.isEmpty {
            plan.best = min(out.count - 1, plan.best)
            plan.options = out
        }
    }

    static func planOnDevice(_ v: VisionSnapshot, zoom: Double = 1, maxZoom: Double = 2.5, night: Bool = false, lensStops: [Double] = [1, 2]) -> ShotPlan {
        let cat = v.category
        let pick = FilterLibrary.pick(category: cat, stats: v.stats, labels: v.labels, night: night)
        var options: [ShotOption] = []
        func add(_ cx: Double, _ cy: Double, _ k: Double, _ title: String, _ shot: String, _ rule: String, _ why: String,
                 _ tip: String = "Hold the phone at chest height, level.", _ h: String = "chest", _ tilt: String = "level") {
            options.append(ShotOption(title: title, shot: shot, rule: rule, box: NRect(x: cx - k / 2, y: cy - k / 2, w: k, h: k),
                                      cameraHeight: h, tilt: tilt, tip: tip, why: why))
        }
        func clamp(_ x: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, x)) }

        if cat == .portrait, let p = v.person, let l = p.lines, p.head != nil,
           case let feas = FramingEngine.feasible(l, currentZoom: zoom, maxZoom: maxZoom).map({ $0.0 }), !feas.isEmpty {
            // Doka-style: 7/10 on the side they stand (lead room where they face), plus a longer cut on the same side.
            let side: Placement = p.facing == .right ? .left : p.facing == .left ? .right : (l.centerX < 0.5 ? .left : .right)
            func opt(_ c: PortraitCut, _ pl: Placement, _ why: String, _ tip: String, _ h: String, _ tilt: String) {
                var o = ShotOption(title: "\(c.name), \(pl.name.lowercased())", shot: c.rawValue, rule: pl == .center ? "center" : "thirds_\(pl.rawValue)",
                                   box: .full, cameraHeight: h, tilt: tilt, tip: tip, why: why)
                o.cut = c; o.place = pl
                options.append(o)
            }
            let primary: PortraitCut = feas.contains(.seven) ? .seven : feas.contains(.half) ? .half : feas[0]
            if night {
                opt(primary, .center, "A centred frame keeps them clear against the dark, with the lights around them.", "Hold very still at chest height.", "chest", "level")
            } else {
                opt(primary, side, "Cut at mid-thigh: the outfit and face, with the scene filling the open side.", "Hold at chest height, level.", "chest", "level")
                if feas.contains(.nine) { opt(.nine, side, "A mid-calf cut lengthens the legs and shows more of the place.", "Lower the phone to waist height, tilt up slightly.", "waist", "up") }
                else if feas.contains(.full) { opt(.full, side, "Head to toe with the setting around them.", "Lower the phone to waist height, keep it level.", "waist", "level") }
                else if feas.contains(.half) && primary != .half { opt(.half, .center, "A closer, centred frame feels direct and intimate.", "Hold at eye level.", "eye", "level") }
            }
        } else if cat == .portrait, let p = v.person {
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
        var plan = ShotPlan(category: cat.rawValue, subject: cat.subjectWord, light: "", distanceAction: action, distanceMeters: meters, distanceTip: tip,
                            options: options, best: 0, filterId: pick.id, filterStrength: pick.strength, filterWhy: pick.why, fromClaude: false)
        let ex = autoExposure(v, night: night)
        plan.exposureBias = ex.0
        plan.exposureWhy = ex.1
        if let p = v.person {
            var sitting = false
            if let l = p.lines, l.kneeSeen { sitting = l.knee - l.hip < 0.9 * l.unit }
            plan.poses = PoseLibrary.suggest(labels: v.labels, sitting: sitting)
        }
        return plan
    }

    /// On-device creative exposure: lift a darker face, keep moody interiors moody, brighten airy scenes.
    static func autoExposure(_ v: VisionSnapshot, night: Bool) -> (Double, String) {
        let L = v.labels.joined(separator: " ").lowercased()
        if night { return (0, "") }
        if v.person != nil, let f = v.faceLuma, v.stats.luma - f > 0.12 { return (0.5, "lifts the face against the bright background") }
        if v.stats.luma < 0.35 && ["restaurant", "bar", "cafe", "candle", "interior", "room"].contains(where: { L.contains($0) }) {
            return (-0.4, "keeps the room moody")
        }
        if ["beach", "snow", "sand"].contains(where: { L.contains($0) }) { return (0.3, "keeps it bright and airy") }
        return (0, "")
    }
}
