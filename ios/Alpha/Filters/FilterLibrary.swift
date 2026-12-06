import Foundation
import SwiftUI

struct FilterParams {
    var exp = 0.0, con = 1.0, sat = 1.0, vib = 0.0, temp = 0.0, tint = 0.0, fade = 0.0, hi = 0.0, sh = 0.0
    var curve = 0.0, mono = 0.0, monoW = SIMD3<Double>(0.3, 0.59, 0.11)
    var grain = 0.0, chroma = 0.0, vig = 0.0, glow = 0.0, glowTh = 0.7, hal = 0.0
    var split = 0.0, shCol = SIMD3<Double>(0, 0, 0), hiCol = SIMD3<Double>(0, 0, 0)
    var mix: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
}

struct AlphaFilter: Identifiable, Equatable {
    let id: String
    let name: String
    let family: String
    let look: String
    let swatch: (Color, Color)
    let p: FilterParams

    static func == (a: AlphaFilter, b: AlphaFilter) -> Bool { a.id == b.id }
}

private func hex(_ v: UInt32) -> Color {
    Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
}

enum FilterLibrary {
    static let families: [(id: String, name: String)] = [("all", "All"), ("ccd", "CCD"), ("film", "Film"), ("street", "Street"), ("clean", "Clean")]

    static let all: [AlphaFilter] = {
        func f(_ id: String, _ name: String, _ fam: String, _ a: UInt32, _ b: UInt32, _ look: String, _ build: (inout FilterParams) -> Void) -> AlphaFilter {
            var p = FilterParams()
            build(&p)
            return AlphaFilter(id: id, name: name, family: fam, look: look, swatch: (hex(a), hex(b)), p: p)
        }
        return [
            f("original", "Original", "clean", 0x8a8a8a, 0xd9d9d9, "no filter") { _ in },
            f("ccd_glow", "CCD Glow", "ccd", 0x9fb6d9, 0xf1d9e6,
              "cool retro digicam: soft highlight glow, gentle magenta, fine digital noise; flattering on faces and the go-to for daytime portraits") {
                $0.exp = 0.1; $0.con = 1.04; $0.sat = 0.92; $0.vib = 0.1; $0.temp = -0.35; $0.tint = 0.22; $0.fade = 0.04; $0.hi = 0.3; $0.sh = 0.1
                $0.glow = 0.38; $0.glowTh = 0.6; $0.grain = 0.025; $0.chroma = 0.03; $0.vig = 0.1; $0.split = 0.6
                $0.shCol = [-0.01, 0, 0.03]; $0.hiCol = [0.03, 0, 0.02]
            },
            f("ccd_cool", "CCD Cool", "ccd", 0x9cc3e8, 0xeaf1fb,
              "cool millennium digicam: thin cool haze, clean whites, soft fine grain, crisp detail; the pick for outdoor daytime portraits in shade, overcast light, pastel outfits and grey or stone backdrops") {
                $0.exp = 0.08; $0.con = 1.02; $0.sat = 0.92; $0.vib = 0.12; $0.temp = -0.3; $0.tint = 0.08; $0.fade = 0.05; $0.hi = 0.3; $0.sh = 0.08
                $0.glow = 0.18; $0.glowTh = 0.72; $0.grain = 0.03; $0.chroma = 0.025; $0.vig = 0.06; $0.split = 0.6
                $0.shCol = [-0.01, 0.005, 0.03]; $0.hiCol = [0, 0.01, 0.025]
            },
            f("ccd_sunset", "CCD Sunset", "ccd", 0xf2a65a, 0xf6dcc0,
              "warm 2000s digicam: golden cast, warm glow around highlights, light noise; great for golden hour and nostalgic street portraits") {
                $0.exp = 0.05; $0.con = 1.1; $0.sat = 1.05; $0.temp = 0.35; $0.tint = 0.1; $0.fade = 0.03; $0.hi = 0.2
                $0.glow = 0.28; $0.glowTh = 0.6; $0.hal = 0.5; $0.grain = 0.03; $0.chroma = 0.04; $0.vig = 0.15
            },
            f("phone_2013", "Phone 2015", "ccd", 0x8d969c, 0xeeebe4,
              "mid-2010s iPhone look: gentle diffusion that softens detail, fine grain, neutral clean whites, soft contrast; made for indoor daylight portraits, cafés and window light") {
                $0.exp = 0.06; $0.con = 0.96; $0.sat = 0.92; $0.vib = 0.05; $0.temp = -0.04; $0.tint = 0.0; $0.fade = 0.05; $0.hi = 0.25; $0.sh = 0.05
                $0.glow = 0.18; $0.glowTh = 0.68; $0.grain = 0.035; $0.chroma = 0.03; $0.vig = 0.08; $0.split = 0.4
                $0.shCol = [0, 0.005, 0.012]; $0.hiCol = [0.015, 0.012, 0.005]; $0.mix = [0.98, 0.02, 0, 0.01, 0.98, 0.01, 0, 0.02, 0.98]
            },
            f("film_portrait", "Portrait 400", "film", 0xe3b48f, 0xf4e7d6,
              "portrait colour negative film: creamy skin tones, soft contrast, warm highlights, fine grain") {
                $0.exp = 0.05; $0.con = 0.95; $0.sat = 0.88; $0.vib = 0.15; $0.temp = 0.15; $0.tint = 0.05; $0.fade = 0.05; $0.hi = 0.25; $0.sh = 0.15
                $0.split = 0.5; $0.shCol = [0, 0.01, 0.02]; $0.hiCol = [0.03, 0.015, -0.01]; $0.grain = 0.05
                $0.mix = [1.02, -0.01, -0.01, 0, 1, 0, -0.02, 0.02, 1]
            },
            f("film_fresh", "Fresh 400", "film", 0x8fc2b0, 0xeef3e6,
              "airy pastel film: cyan-green shadows, soft pastel highlights, low contrast; lovely with greenery and overcast days") {
                $0.exp = 0.08; $0.con = 0.94; $0.sat = 0.9; $0.temp = -0.1; $0.tint = -0.08; $0.fade = 0.06; $0.hi = 0.2
                $0.split = 0.7; $0.shCol = [-0.02, 0.02, 0.03]; $0.hiCol = [0.02, 0.01, 0]; $0.grain = 0.05
            },
            f("film_gold", "Gold 200", "film", 0xe9b83c, 0xf7e2a6,
              "sunny consumer film: warm golden saturation, punchy reds and yellows, visible grain; great for food and sunny travel") {
                $0.con = 1.08; $0.sat = 1.12; $0.vib = 0.1; $0.temp = 0.3; $0.fade = 0.03
                $0.split = 0.6; $0.shCol = [0.01, 0, -0.01]; $0.hiCol = [0.04, 0.02, -0.02]; $0.grain = 0.06; $0.vig = 0.12
            },
            f("film_tungsten", "Cine 800T", "film", 0x3f6fa3, 0xe0614b,
              "tungsten cinema film: cool teal night tones, red halation around lights, heavier grain; made for night, neon and dim interiors") {
                $0.con = 1.05; $0.sat = 0.95; $0.temp = -0.45; $0.tint = 0.05; $0.fade = 0.04; $0.glow = 0.32; $0.glowTh = 0.7; $0.hal = 1
                $0.split = 0.8; $0.shCol = [-0.02, 0.01, 0.04]; $0.hiCol = [0.03, 0.01, -0.02]; $0.grain = 0.07
            },
            f("street_pos", "Street Positive", "street", 0xc8372d, 0x1f3f6e,
              "compact street camera positive film: deep contrast, rich saturated colour, dark vignette") {
                $0.con = 1.22; $0.sat = 1.18; $0.vib = 0.1; $0.curve = 0.4; $0.temp = 0.05; $0.sh = -0.05; $0.hi = 0.15; $0.vig = 0.25; $0.grain = 0.04
                $0.split = 0.4; $0.shCol = [0, 0, 0.02]; $0.hiCol = [0.02, 0.01, 0]
            },
            f("clean_natural", "Natural", "clean", 0x9cc0e6, 0xf4efe6, "true-to-life: slight clarity, protected highlights, gentle vibrance") {
                $0.exp = 0.03; $0.con = 1.03; $0.sat = 1.02; $0.vib = 0.12; $0.hi = 0.2; $0.sh = 0.1
            },
            f("night_natural", "Night Natural", "clean", 0x2b2f3a, 0xe9b46a,
              "natural night look: keeps shadows deep and lamps warm, soft bloom on lights, light grain; Alpha also lifts the face a little. For dim rooms, evenings and night portraits without flash") {
                $0.exp = 0.0; $0.con = 1.06; $0.sat = 1.0; $0.vib = 0.12; $0.temp = 0.06; $0.tint = 0.02; $0.hi = 0.28; $0.sh = 0.06; $0.curve = 0.15
                $0.glow = 0.14; $0.glowTh = 0.78; $0.grain = 0.025; $0.vig = 0.08
            },
            f("clean_haze", "Airy", "clean", 0xa9c6e8, 0xf2f6fb,
              "bright airy daily look: cool clean whites, soft contrast, faint glow; good for bright portraits, beaches and minimal interiors") {
                $0.exp = 0.12; $0.con = 0.92; $0.sat = 0.86; $0.temp = -0.2; $0.fade = 0.07; $0.hi = 0.3; $0.glow = 0.12; $0.glowTh = 0.75
                $0.split = 0.6; $0.shCol = [-0.01, 0, 0.03]; $0.hiCol = [0, 0.01, 0.02]
            },
            f("clean_cafe", "Café Warm", "clean", 0xc98a4b, 0xf3e2cc,
              "warm appetising look: cosy warmth, lifted shadows, richer colour; for food, coffee and café interiors") {
                $0.exp = 0.06; $0.con = 1.05; $0.sat = 1.08; $0.vib = 0.2; $0.temp = 0.25; $0.tint = 0.03; $0.sh = 0.15; $0.hi = 0.15; $0.vig = 0.1; $0.fade = 0.02
            },
            f("clean_crisp", "Crisp Air", "clean", 0x3e8ed0, 0xd8ecf7,
              "crisp landscape look: clear blue skies, recovered highlights, open shadows, strong vibrance") {
                $0.con = 1.12; $0.sat = 1.08; $0.vib = 0.3; $0.temp = -0.05; $0.hi = 0.35; $0.sh = 0.2; $0.curve = 0.2; $0.vig = 0.05
            },
        ]
    }()

    static func byId(_ id: String) -> AlphaFilter { all.first { $0.id == id } ?? all[0] }

    /// On-device filter choice from scene category, Apple's scene labels and the light.
    static func pick(category: SceneCategory, stats s: SceneStats, labels: [String] = [], night darkExposure: Bool = false, flash: Bool = false) -> (id: String, strength: Double, why: String) {
        let L = labels.joined(separator: " ").lowercased()
        func has(_ words: [String]) -> Bool { words.contains { L.contains($0) } }
        let night = darkExposure || s.luma < 0.22 || has(["night", "neon", "concert", "fireworks"])
        let golden = has(["sunset", "sunrise", "dusk", "golden"]) || (s.warmth > 0.09 && s.luma > 0.3)
        let warm = s.warmth > 0.05, cool = s.warmth < -0.02
        let flat = s.contrast < 0.45, bright = s.luma > 0.58
        let green = s.green > 0.04 || has(["grass", "tree", "plant", "forest", "garden", "foliage", "park", "leaf"])
        let window = has(["window", "curtain", "blinds"])
        let indoor = has(["indoor", "interior", "room", "office", "computer", "desk", "furniture", "restaurant", "cafe", "kitchen", "classroom", "screen", "monitor", "laptop"])
        let office = has(["office", "computer", "desk", "monitor", "laptop", "screen", "keyboard"])
        let beachSnow = has(["beach", "snow", "ocean", "sea", "shore", "sand"])
        let what = category.subjectWord
        let light = night ? "low light" : golden ? "golden light" : warm ? "warm light" : bright ? "bright light" : flat ? "soft, flat light" : "this light"

        switch category {
        case .portrait, .pet:
            if night && flash { return ("ccd_glow", 0.85, "Flash plus CCD glow gives \(what) the classic digicam night look.") }
            if night { return ("night_natural", 0.9, "Keeps the shadows deep and the lights warm while lifting \(what)'s face.") }
            if golden { return indoor ? ("film_portrait", 0.85, "Creamy, warm film tones flatter \(what) in golden light.")
                                      : ("ccd_sunset", 0.85, "A warm digicam glow makes \(what) feel like a golden-hour memory.") }
            if indoor && s.luma < 0.3 { return ("night_natural", 0.85, "Keeps the dim room moody and the lamps warm while lifting \(what)'s face.") }
            if window || indoor || office { return ("phone_2013", 0.85, "Gentle diffusion and fine grain soften \(what) for a quiet old-iPhone feel.") }
            if cool || flat || beachSnow || s.luma > 0.7 { return ("ccd_cool", 0.85, "A thin cool haze and soft grain give \(what) a clean millennium-digicam feel.") }
            if green && !warm { return ("ccd_cool", 0.85, "Cool, clean tones and soft grain keep \(what) fresh against the greenery.") }
            return ("ccd_glow", 0.85, "A soft glow for \(what), keeping detail with a retro digicam feel.")
        case .food:
            if night || s.luma < 0.35 { return ("clean_cafe", 0.85, "Warm, cosy tones keep \(what) appetising in \(light).") }
            if bright && !indoor { return ("film_gold", 0.85, "Golden film colour makes \(what) look sunny and rich.") }
            if has(["coffee", "dessert", "cake", "pastry", "bread", "baked"]) { return ("clean_cafe", 0.85, "Warmth and lifted shadows make \(what) look inviting.") }
            return warm ? ("film_gold", 0.8, "Rich golden colour brings out \(what).") : ("clean_cafe", 0.85, "Warmth and richer colour make \(what) look delicious.")
        case .landscape:
            if night { return ("film_tungsten", 0.85, "Cinematic night tones suit \(what).") }
            if golden { return ("film_gold", 0.85, "Golden film tones enrich \(what) in \(light).") }
            if beachSnow { return ("clean_haze", 0.85, "Clean, airy whites suit \(what).") }
            if flat { return ("film_fresh", 0.85, "Soft pastel film colour suits \(what) in \(light).") }
            return ("clean_crisp", 0.85, "Clear skies and open shadows bring out \(what).")
        case .architecture, .street:
            if night { return ("film_tungsten", 0.85, "Neon-friendly cinematic tones suit \(what) at night.") }
            if golden { return ("ccd_sunset", 0.8, "A warm digicam cast gives \(what) a nostalgic glow.") }
            return ("street_pos", 0.85, "Deep contrast and rich colour give \(what) a punchy street look.")
        case .interior:
            if window { return ("phone_2013", 0.8, "Soft window light and faint grain give \(what) a quiet mood.") }
            return warm ? ("clean_cafe", 0.85, "A warm, cosy look suits \(what).") : ("clean_haze", 0.85, "A bright, clean look suits \(what).")
        default:
            if night { return ("film_tungsten", 0.8, "Cinematic tones suit \(what) in low light.") }
            return cool ? ("clean_haze", 0.85, "A clean, airy look suits \(what) in \(light).")
                : ("clean_natural", 0.85, "A clean, true-to-life look suits \(what) in \(light).")
        }
    }
}
