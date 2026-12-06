import Foundation
import Security

/// API key lives in the Keychain; everything else in UserDefaults.
enum Keychain {
    private static let service = "com.orangelasagna.alpha"
    private static let account = "claude-api-key"

    static func read() -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func write(_ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct ModelInfo {
    let id: String
    let name: String
    let inUsd: Double
    let outUsd: Double
}

enum AppSettings {
    static let models = [
        ModelInfo(id: "claude-sonnet-5-5", name: "Sonnet 5.5 · best picks (~US$0.012)", inUsd: 2, outUsd: 10),
        ModelInfo(id: "claude-haiku-5-5", name: "Haiku 5.5 · fastest (~US$0.0006)", inUsd: 0.1, outUsd: 0.5),
    ]

    private static let d = UserDefaults.standard

    static var apiKey: String {
        get { Keychain.read() }
        set { Keychain.write(newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    static var model: String {
        get { d.string(forKey: "model") ?? "claude-sonnet-5-5" }
        set { d.set(newValue, forKey: "model") }
    }
    static var cap: Double {
        get { d.object(forKey: "cap") == nil ? 5 : d.double(forKey: "cap") }
        set { d.set(max(0, newValue), forKey: "cap") }
    }
    static var keepOriginal: Bool {
        get { d.object(forKey: "keepOriginal") == nil ? true : d.bool(forKey: "keepOriginal") }
        set { d.set(newValue, forKey: "keepOriginal") }
    }
    static var watermark: Bool {
        get { d.bool(forKey: "watermark") }
        set { d.set(newValue, forKey: "watermark") }
    }
    static var grid: Bool {
        get { d.bool(forKey: "grid") }
        set { d.set(newValue, forKey: "grid") }
    }
    /// Target photo size in megapixels: 12, 24 or 48.
    static var photoMP: Int {
        get { d.object(forKey: "photoMP") == nil ? 24 : d.integer(forKey: "photoMP") }
        set { d.set(newValue, forKey: "photoMP") }
    }
    /// Framing style: how much room Alpha leaves around the subject.
    static var framing: String {
        get { d.string(forKey: "framing") ?? "balanced" }
        set { d.set(newValue, forKey: "framing") }
    }
    /// Extra room multiplier and maximum zoom for the framing style.
    static var framingRoom: Double { framing == "wide" ? 1.28 : framing == "tight" ? 1.0 : 1.12 }
    static var maxComposeZoom: Double { framing == "wide" ? 2.0 : framing == "tight" ? 3.0 : 2.5 }

    /// Auto-shoot countdown in seconds after the framing locks; 0 = off.
    static var autoShoot: Double {
        get { d.object(forKey: "autoShoot") == nil ? 2 : d.double(forKey: "autoShoot") }
        set { d.set(newValue, forKey: "autoShoot") }
    }
    static var haptics: Bool {
        get { d.object(forKey: "haptics") == nil ? true : d.bool(forKey: "haptics") }
        set { d.set(newValue, forKey: "haptics") }
    }
    /// Daytime AI light for faces darker than the scene (on by default).
    static var aiLight: Bool {
        get { d.object(forKey: "aiLight") == nil ? true : d.bool(forKey: "aiLight") }
        set { d.set(newValue, forKey: "aiLight") }
    }
    /// Pose ideas and pose series for portraits (on by default).
    static var poses: Bool {
        get { d.object(forKey: "poses") == nil ? true : d.bool(forKey: "poses") }
        set { d.set(newValue, forKey: "poses") }
    }
    static var retouchNew: Bool {
        get { d.bool(forKey: "retouchNew") }
        set { d.set(newValue, forKey: "retouchNew") }
    }

    static var heif: Bool {
        get { d.object(forKey: "heif") == nil ? true : d.bool(forKey: "heif") }
        set { d.set(newValue, forKey: "heif") }
    }

    static var modelInfo: ModelInfo { models.first { $0.id == model } ?? models[0] }
}

/// Monthly spend guard, computed from the token usage Anthropic reports.
enum Spend {
    private static let d = UserDefaults.standard
    private static var monthKey: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        return f.string(from: Date())
    }

    static var thisMonth: (usd: Double, calls: Int) {
        guard d.string(forKey: "spendMonth") == monthKey else { return (0, 0) }
        return (d.double(forKey: "spendUsd"), d.integer(forKey: "spendCalls"))
    }

    static func add(inputTokens: Int, outputTokens: Int) {
        let m = AppSettings.modelInfo
        let usd = (Double(inputTokens) * m.inUsd + Double(outputTokens) * m.outUsd) / 1_000_000
        var cur = thisMonth
        cur.usd += usd
        cur.calls += 1
        d.set(monthKey, forKey: "spendMonth")
        d.set(cur.usd, forKey: "spendUsd")
        d.set(cur.calls, forKey: "spendCalls")
    }

    enum Block { case noKey, cap }
    static func check() -> Block? {
        if AppSettings.apiKey.isEmpty { return .noKey }
        if thisMonth.usd >= AppSettings.cap { return .cap }
        return nil
    }
}
