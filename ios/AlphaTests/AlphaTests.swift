import XCTest
import CoreImage
import UIKit
@testable import Alpha

// MARK: helpers

/// A standing person seen at 1×: eyes at y 0.25, eye-to-shoulder 0.06 of the frame height.
private func standingLines() -> BodyLines {
    BodyLines(top: 0.213, eye: 0.25, unit: 0.06, shoulder: 0.31, hip: 0.46, knee: 0.57, ankle: 0.68,
              centerX: 0.45, left: 0.38, right: 0.52, kneeSeen: true, ankleSeen: true)
}
private let head = CGPoint(x: 0.45, y: 0.26)

private func person(_ l: BodyLines = standingLines()) -> PersonInfo {
    PersonInfo(box: NRect(x: l.left, y: l.top, w: l.right - l.left, h: l.ankle - l.top), head: head, cut: .fullBody,
               facing: .front, distance: 2.2, feet: true, lines: l)
}

// MARK: framing (Doka-style cuts)

final class FramingTests: XCTestCase {
    func testSevenTenthsPutsEyesOnUpperThirdAndCutsMidThigh() {
        let l = standingLines()
        let f = FramingEngine.portrait(l, head: head, cut: .seven, place: .left, zoom: 1, maxZoom: 3, lensStops: [])
        let eyeRel = (l.eye - f.crop.y) / f.crop.h
        XCTAssertEqual(eyeRel, 0.34, accuracy: 0.01, "eye line on the upper third")
        let bottom = f.crop.y + f.crop.h
        XCTAssertGreaterThan(bottom, l.hip, "cut below the hips")
        XCTAssertLessThan(bottom, l.knee, "cut above the knees (mid-thigh)")
        XCTAssertGreaterThan(l.top, f.crop.y, "head fully inside")
        let headroom = (l.top - f.crop.y) / f.crop.h
        XCTAssertTrue((0.15...0.3).contains(headroom), "Doka-like headroom, got \(headroom)")
        XCTAssertEqual(f.crop.w, f.crop.h, accuracy: 1e-9)
    }

    func testPlacementLeftThirdAndCentre() {
        let l = standingLines()
        let left = FramingEngine.portrait(l, head: head, cut: .seven, place: .left, zoom: 1, maxZoom: 3, lensStops: [])
        let mid = FramingEngine.portrait(l, head: head, cut: .seven, place: .center, zoom: 1, maxZoom: 3, lensStops: [])
        let subjectX = 0.5 * l.centerX + 0.5 * Double(head.x)
        XCTAssertEqual((subjectX - left.crop.x) / left.crop.w, 0.37, accuracy: 0.02)
        XCTAssertEqual((subjectX - mid.crop.x) / mid.crop.w, 0.5, accuracy: 0.02)
    }

    func testNineTenthsAndFullBodyCuts() {
        let l = standingLines()
        let nine = FramingEngine.portrait(l, head: head, cut: .nine, place: .left, zoom: 1, maxZoom: 3, lensStops: [])
        let nb = nine.crop.y + nine.crop.h
        XCTAssertTrue(nb > l.knee && nb < l.ankle, "9/10 cuts between knee and ankle")
        let full = FramingEngine.portrait(l, head: head, cut: .full, place: .center, zoom: 1, maxZoom: 3, lensStops: [])
        XCTAssertGreaterThan(full.crop.y + full.crop.h, l.ankle, "full body keeps the feet")
    }

    func testZoomCapAndLensSnap() {
        let l = standingLines()
        let capped = FramingEngine.portrait(l, head: head, cut: .closeUp, place: .center, zoom: 1, maxZoom: 2, lensStops: [])
        XCTAssertGreaterThanOrEqual(capped.crop.h, 0.5 - 1e-9, "never tighter than the 2× cap")
        let snapped = FramingEngine.portrait(l, head: head, cut: .nine, place: .left, zoom: 1, maxZoom: 3, lensStops: [1, 2])
        XCTAssertEqual(1 / snapped.crop.h, 2, accuracy: 0.001, "1.95× snaps to the real 2× lens")
    }

    func testFeasibleCutsAndOffsetIsTranslationFree() {
        let l = standingLines()
        let feas = FramingEngine.feasible(l, currentZoom: 1, maxZoom: 3).map { $0.0 }
        XCTAssertTrue(feas.contains(.seven) && feas.contains(.nine) && feas.contains(.full))
        var moved = l
        moved.eye += 0.1; moved.top += 0.1; moved.shoulder += 0.1; moved.hip += 0.1; moved.knee += 0.1; moved.ankle += 0.1
        let h2 = CGPoint(x: head.x, y: head.y + 0.1)
        let a = FramingEngine.portrait(l, head: head, cut: .seven, place: .left, zoom: 1, maxZoom: 3, lensStops: [])
        let b = FramingEngine.portrait(moved, head: h2, cut: .seven, place: .left, zoom: 1, maxZoom: 3, lensStops: [])
        XCTAssertEqual(a.offset.x, b.offset.x, accuracy: 1e-6)
        XCTAssertEqual(a.offset.y, b.offset.y, accuracy: 1e-6)
    }

    func testTooCloseMeansNoFullBody() {
        var l = standingLines()
        l.ankle = 1.4; l.knee = 1.1; l.ankleSeen = false; l.kneeSeen = false
        let feas = FramingEngine.feasible(l, currentZoom: 1, maxZoom: 3).map { $0.0 }
        XCTAssertFalse(feas.contains(.full))
        XCTAssertFalse(feas.contains(.nine))
    }
}

// MARK: post-capture correction crop

final class CorrectionCropTests: XCTestCase {
    func testNoCropWhenAlreadyRight() {
        XCTAssertNil(AppModel.correctionCrop(anchor: CGPoint(x: 0.4, y: 0.3), target: CGPoint(x: 0.4, y: 0.3)))
    }

    func testSmallShiftLandsHeadOnTarget() throws {
        let a = CGPoint(x: 0.43, y: 0.32), t = CGPoint(x: 0.4, y: 0.3)
        let c = try XCTUnwrap(AppModel.correctionCrop(anchor: a, target: t))
        XCTAssertGreaterThanOrEqual(c.w, 0.84)
        XCTAssertGreaterThanOrEqual(c.x, -1e-9); XCTAssertGreaterThanOrEqual(c.y, -1e-9)
        XCTAssertLessThanOrEqual(c.x + c.w, 1 + 1e-9); XCTAssertLessThanOrEqual(c.y + c.h, 1 + 1e-9)
        XCTAssertEqual((Double(a.x) - c.x) / c.w, Double(t.x), accuracy: 1e-6)
        XCTAssertEqual((Double(a.y) - c.y) / c.h, Double(t.y), accuracy: 1e-6)
    }

    func testRefusesLargeCrops() {
        XCTAssertNil(AppModel.correctionCrop(anchor: CGPoint(x: 0.2, y: 0.3), target: CGPoint(x: 0.5, y: 0.3)))
    }
}

// MARK: Claude request and response

final class ClaudeContractTests: XCTestCase {
    /// Structured outputs need every object closed and every property required.
    private func checkClosed(_ node: Any, path: String = "$") {
        guard let d = node as? [String: Any] else {
            if let a = node as? [Any] { a.forEach { checkClosed($0, path: path) } }
            return
        }
        for banned in ["minItems", "maxItems", "minimum", "maximum", "minLength", "maxLength"] {
            XCTAssertNil(d[banned], "\(path) uses unsupported \(banned)")
        }
        if (d["type"] as? String) == "object" {
            XCTAssertEqual(d["additionalProperties"] as? Bool, false, "\(path) must set additionalProperties false")
            let props = (d["properties"] as? [String: Any]) ?? [:]
            XCTAssertEqual(Set((d["required"] as? [String]) ?? []), Set(props.keys), "\(path) must require every property")
            for (k, v) in props { checkClosed(v, path: "\(path).\(k)") }
        }
        if let items = d["items"] { checkClosed(items, path: path + "[]") }
        if let e = d["enum"] as? [String] { XCTAssertFalse(e.isEmpty, "\(path) empty enum") }
    }

    func testSchemaIsValidForStructuredOutputs() throws {
        let schema = Planner.schema
        checkClosed(schema)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: schema))
        let props = try XCTUnwrap(schema["properties"] as? [String: Any])
        for key in ["scene", "distance", "options", "best", "filter", "exposure", "poses"] { XCTAssertNotNil(props[key], key) }
        let filterIds = try XCTUnwrap(((props["filter"] as? [String: Any])?["properties"] as? [String: Any])?["id"] as? [String: Any])["enum"] as? [String]
        XCTAssertFalse(filterIds?.contains("original") ?? true)
        XCTAssertFalse(filterIds?.contains("street_mono") ?? true, "black and white filter removed")
        let poseIds = ((((props["poses"] as? [String: Any])?["items"] as? [String: Any])?["properties"] as? [String: Any])?["id"] as? [String: Any])?["enum"] as? [String]
        XCTAssertEqual(poseIds?.count, 25)
    }

    func testRequestBodyUsesStructuredOutputNotForcedTools() throws {
        let body = Planner.requestBody(jpeg: Data([0xff, 0xd8, 0xff]), context: ["category": "portrait"])
        XCTAssertNil(body["tool_choice"], "Sonnet/Opus 5.5 reject forced tool use")
        XCTAssertNil(body["tools"])
        let format = try XCTUnwrap((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))
        let text = (((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])?.last?["text"] as? String) ?? ""
        XCTAssertTrue(text.contains("Pose catalogue") && text.contains("Filter catalogue"))
    }

    func testExtractJSONFromTextBlock() {
        let resp: [String: Any] = ["content": [["type": "thinking", "thinking": "…"], ["type": "text", "text": "Here you go {\"options\": [], \"best\": 0}"]]]
        XCTAssertNotNil(Planner.extractJSON(resp)?["options"])
    }

    func testParseHandlesCasingClampsAndBadPoses() {
        let json: [String: Any] = [
            "scene": ["category": "portrait", "subject": "the woman in the blue scarf", "light": "window light"],
            "distance": ["action": "ok", "meters": 0, "tip": ""],
            "options": [["title": "7/10 body, left third", "cut": "SEVEN_TENTHS", "placement": "Left", "box": ["x": 0.1, "y": 0.1, "w": 0.6, "h": 0.6],
                         "camera_height": "Chest", "tilt": "level", "tip": "", "why": "x"]],
            "best": 5,
            "filter": ["id": "street_mono", "strength": 3, "why": "x"],
            "exposure": ["bias": 2.5, "why": "lift the face"],
            "poses": [["id": "hands_face", "tip": "Cup your cheeks"], ["id": "nope", "tip": "x"], ["id": "hands_face", "tip": "dup"],
                      ["id": "LEAN_RAIL", "tip": ""]],
        ]
        let plan = Planner.parse(json)
        XCTAssertEqual(plan.options.first?.cut, .seven)
        XCTAssertEqual(plan.options.first?.place, .left)
        XCTAssertEqual(plan.best, 0)
        XCTAssertEqual(plan.filterId, "clean_natural", "unknown or removed filter falls back")
        XCTAssertEqual(plan.filterStrength, 1)
        XCTAssertEqual(plan.exposureBias, 1)
        XCTAssertEqual(plan.poses.map { $0.id }, ["hands_face", "lean_rail"])
        XCTAssertFalse(plan.poses[1].tip.isEmpty, "empty tip falls back to the catalogue tip")
    }

    func testResolveGivesExactCropsAndDropsDuplicates() {
        var plan = Planner.parse([
            "options": [
                ["title": "a", "cut": "seven_tenths", "placement": "left", "box": ["x": 0, "y": 0, "w": 1, "h": 1]],
                ["title": "b", "cut": "seven_tenths", "placement": "left", "box": ["x": 0, "y": 0, "w": 1, "h": 1]],
                ["title": "c", "cut": "nine_tenths", "placement": "left", "box": ["x": 0, "y": 0, "w": 1, "h": 1]],
            ],
            "best": 2,
        ])
        Planner.resolve(&plan, person: person(), zoom: 1, maxZoom: 3, lensStops: [1, 2])
        XCTAssertEqual(plan.options.count, 2)
        XCTAssertTrue(plan.options.allSatisfy { $0.exact })
        XCTAssertLessThan(plan.best, plan.options.count)
        let seven = plan.options[0].crop
        XCTAssertEqual((0.25 - seven.y) / seven.h, 0.34, accuracy: 0.02)
    }

    func testOnDevicePlanForPortraitHasPosesAndExposure() {
        var v = VisionSnapshot()
        v.category = .portrait
        v.person = person()
        v.labels = ["coffee", "cafe"]
        v.stats.luma = 0.7
        v.faceLuma = 0.35
        let plan = Planner.planOnDevice(v, zoom: 1, maxZoom: 3, night: false, lensStops: [1, 2])
        XCTAssertFalse(plan.options.isEmpty)
        XCTAssertTrue(plan.options.allSatisfy { $0.cut != nil })
        XCTAssertEqual(plan.exposureBias, 0.5, "backlit face gets lifted")
        XCTAssertTrue((3...5).contains(plan.poses.count))
        XCTAssertTrue(plan.poses.contains { $0.id == "hold_cup" }, "a café suggests the cup pose")
        let night = Planner.planOnDevice(v, zoom: 1, maxZoom: 3, night: true, lensStops: [1, 2])
        XCTAssertEqual(night.exposureBias, 0, "no creative exposure at night")
        XCTAssertEqual(night.options.count, 1, "one centred option at night")
    }
}

// MARK: poses and filters

final class LibraryTests: XCTestCase {
    func testPoseLibraryIsComplete() {
        XCTAssertEqual(PoseLibrary.all.count, 25)
        XCTAssertEqual(Set(PoseLibrary.ids).count, 25, "unique ids")
        for p in PoseLibrary.all {
            XCTAssertEqual(p.pts.count, 11, p.id)
            XCTAssertTrue(p.pts.allSatisfy { (-0.05...1.25).contains($0.y) && (-0.05...1.05).contains($0.x) }, p.id)
        }
    }

    func testSittingSuggestionsSkipStandingPoses() {
        let ideas = PoseLibrary.suggest(labels: ["bench"], sitting: true)
        XCTAssertFalse(ideas.isEmpty)
        XCTAssertTrue(ideas.allSatisfy { PoseLibrary.byId($0.id).posture != .standing })
    }

    func testNoBlackAndWhiteFilters() {
        XCTAssertTrue(FilterLibrary.all.allSatisfy { $0.p.mono == 0 })
        XCTAssertEqual(Set(FilterLibrary.all.map { $0.id }).count, FilterLibrary.all.count)
        XCTAssertNotNil(FilterLibrary.all.first { $0.id == "ccd_cool" })
        XCTAssertNotNil(FilterLibrary.all.first { $0.id == "night_natural" })
    }

    func testFilterRulesMatchDokaPicks() {
        var s = SceneStats()
        s.luma = 0.15
        XCTAssertEqual(FilterLibrary.pick(category: .portrait, stats: s, night: true).id, "night_natural")
        s.luma = 0.5; s.warmth = -0.05
        XCTAssertEqual(FilterLibrary.pick(category: .portrait, stats: s, labels: ["outdoor", "wall"]).id, "ccd_cool")
        s.warmth = 0
        XCTAssertEqual(FilterLibrary.pick(category: .portrait, stats: s, labels: ["cafe", "indoor"]).id, "phone_2013")
        s.sat = 0.05; s.contrast = 0.8
        XCTAssertNotEqual(FilterLibrary.pick(category: .street, stats: s).id, "street_mono")
    }
}

// MARK: photo pipeline (runs the real Core Image + Vision code)

final class PipelineTests: XCTestCase {
    override func setUp() {
        // JPEG output and no watermark so results are predictable on the simulator.
        AppSettings.heif = false
        AppSettings.watermark = false
    }

    private func samplePhoto() -> Data {
        let size = CGSize(width: 600, height: 800)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 0.85, green: 0.9, blue: 1, alpha: 1).setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.35, green: 0.28, blue: 0.25, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 240, y: 160, width: 120, height: 150))
            UIColor(red: 0.15, green: 0.2, blue: 0.35, alpha: 1).setFill(); ctx.fill(CGRect(x: 200, y: 320, width: 200, height: 480))
        }
        return img.jpegData(compressionQuality: 0.9)!
    }

    func testProcessWithAllEnhancements() {
        let out = PhotoPipeline.process(data: samplePhoto(), filterId: "ccd_cool", amount: 0.85, crop: nil, retouch: true, nightLift: true, aiLight: 0.8)
        XCTAssertNotNil(out.data)
        XCTAssertNotNil(out.thumb)
        XCTAssertNotNil(out.preview)
        if !out.labels.isEmpty { XCTAssertNotNil(out.before, "a wipe needs the before image") }
    }

    func testCorrectionCropChangesSize() throws {
        let out = PhotoPipeline.process(data: samplePhoto(), filterId: "original", amount: 1, crop: NRect(x: 0.05, y: 0.05, w: 0.9, h: 0.9))
        let data = try XCTUnwrap(out.data)
        let img = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(img.size.width * img.scale, 540, accuracy: 2)
    }

    func testEveryFilterRenders() {
        let ci = CIImage(data: samplePhoto())!
        for f in FilterLibrary.all {
            let out = FilterRenderer.shared.apply(f, to: ci, amount: 0.9, seed: 3)
            XCTAssertNotNil(FilterRenderer.shared.cgImage(out), f.id)
        }
    }
}

// MARK: storage and smoothing

final class MiscTests: XCTestCase {
    func testOldAlbumEntriesStillLoad() throws {
        let old = """
        {"id":"a","date":0,"filterId":"ccd_glow","amount":0.8,"crop":{"x":0,"y":0,"w":1,"h":1},"why":"","retouch":false,"source":"camera"}
        """
        let item = try JSONDecoder().decode(AlbumItem.self, from: Data(old.utf8))
        XCTAssertNil(item.aiLight)
        XCTAssertNil(item.nightLift)
    }

    func testOneEuroDampsJitterAndFollowsMoves() {
        var f = OneEuro()
        var t = Date()
        var last = CGPoint.zero
        for i in 0..<30 {
            t = t.addingTimeInterval(1.0 / 15)
            last = f.filter(CGPoint(x: 0.5 + (i % 2 == 0 ? 0.01 : -0.01), y: 0.5), t)
        }
        XCTAssertEqual(last.x, 0.5, accuracy: 0.006, "jitter is damped")
        for _ in 0..<15 {
            t = t.addingTimeInterval(1.0 / 15)
            last = f.filter(CGPoint(x: 0.8, y: 0.5), t)
        }
        XCTAssertEqual(last.x, 0.8, accuracy: 0.02, "a real move is followed within a second")
    }
}
