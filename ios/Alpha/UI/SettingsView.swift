import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = AppSettings.apiKey
    @State private var modelId = AppSettings.model
    @State private var cap = String(format: "%.2f", AppSettings.cap)
    @State private var photoMP = AppSettings.photoMP
    @State private var framing = AppSettings.framing
    @State private var haptics = AppSettings.haptics
    @State private var autoShoot = AppSettings.autoShoot
    @State private var retouchNew = AppSettings.retouchNew
    @State private var aiLight = AppSettings.aiLight
    @State private var poses = AppSettings.poses
    @State private var confirmClear = false
    @State private var albumCount = AlbumStore.shared.items.count
    @State private var heif = AppSettings.heif
    @State private var keepOriginal = AppSettings.keepOriginal
    @State private var watermark = AppSettings.watermark
    @State private var testResult = ""
    @State private var testing = false
    @State private var spend = Spend.thisMonth

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("sk-ant-…", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: key) { _, v in AppSettings.apiKey = v }
                    HStack {
                        Button(testing ? "Testing…" : "Test key") { test() }.disabled(testing || key.isEmpty)
                        Spacer()
                        Text(testResult).font(.footnote).foregroundStyle(testResult.hasPrefix("✓") ? .green : .orange)
                    }
                    LabeledContent("Last analysis") { Text(ClaudeStatus.summary).font(.footnote).multilineTextAlignment(.trailing) }
                    Picker("Model", selection: $modelId) {
                        ForEach(AppSettings.models, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: modelId) { _, v in AppSettings.model = v }
                } header: { Text("Claude") } footer: { Text("Your key is stored in this iPhone's Keychain and only sent to Anthropic.") }

                Section {
                    HStack {
                        Text("Monthly cap (US$)")
                        Spacer()
                        TextField("5.00", text: $cap).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90)
                            .onChange(of: cap) { _, v in if let d = Double(v) { AppSettings.cap = d } }
                    }
                    LabeledContent("This month", value: String(format: "US$%.3f · %d analyses", spend.usd, spend.calls))
                    ProgressView(value: min(1, AppSettings.cap > 0 ? spend.usd / AppSettings.cap : 1))
                        .tint(spend.usd >= AppSettings.cap ? .orange : .green)
                } header: { Text("Spend guard") } footer: { Text("Alpha stops calling Claude at the cap and uses free on-device suggestions instead.") }

                Section {
                    Picker("Framing style", selection: $framing) {
                        Text("Wide · more scene (max 2×)").tag("wide")
                        Text("Balanced (max 2.5×)").tag("balanced")
                        Text("Tight · closer (max 3×)").tag("tight")
                    }
                    .onChange(of: framing) { _, v in AppSettings.framing = v }
                    Picker("Auto-shoot when locked", selection: $autoShoot) {
                        Text("Off").tag(0.0)
                        Text("After 1 s").tag(1.0)
                        Text("After 2 s").tag(2.0)
                        Text("After 3 s").tag(3.0)
                    }
                    .onChange(of: autoShoot) { _, v in AppSettings.autoShoot = v }
                    Toggle("Haptic guidance", isOn: $haptics).onChange(of: haptics) { _, v in AppSettings.haptics = v }
                    Toggle("Pose ideas and pose series", isOn: $poses).onChange(of: poses) { _, v in AppSettings.poses = v }
                } header: { Text("Composition") } footer: { Text("How much room Alpha leaves around your subject, and how far it may zoom in when composing. With auto-shoot, Alpha takes the photo once the rings lock and you hold steady; tap the countdown to cancel. Tap anything in the viewfinder to make it your subject.") }

                Section {
                    Toggle("AI light for daytime portraits", isOn: $aiLight).onChange(of: aiLight) { _, v in AppSettings.aiLight = v }
                } header: { Text("Light") } footer: { Text("When a face is darker than the scene (backlight, shade), the AI light chip appears and Alpha brightens the face and softens the skin after the shot. Tap the chip to skip it for one photo; switch it on or off later in the editor.") }

                Section("Photos") {
                    Picker("Photo size", selection: $photoMP) {
                        Text("12 MP").tag(12); Text("24 MP").tag(24); Text("48 MP").tag(48)
                    }
                    .onChange(of: photoMP) { _, v in AppSettings.photoMP = v; model.camera.setPhotoSize() }
                    Toggle("HEIF (smaller files)", isOn: $heif).onChange(of: heif) { _, v in AppSettings.heif = v }
                    Toggle("Also save the unedited photo", isOn: $keepOriginal).onChange(of: keepOriginal) { _, v in AppSettings.keepOriginal = v }
                    Toggle("\"Shot on Alpha\" watermark", isOn: $watermark).onChange(of: watermark) { _, v in AppSettings.watermark = v }
                    Toggle("Light retouch on new photos", isOn: $retouchNew).onChange(of: retouchNew) { _, v in AppSettings.retouchNew = v }
                    LabeledContent("Current photo size", value: model.camera.photoSizeLabel)
                }

                Section {
                    LabeledContent("Photos in album", value: "\(albumCount) of \(AlbumStore.limit) · \(AlbumStore.shared.sizeLabel)")
                    Button("Clear album", role: .destructive) { confirmClear = true }.disabled(albumCount == 0)
                } header: { Text("Album") } footer: { Text("The album keeps the untouched originals of your last \(AlbumStore.limit) shots so you can re-edit them. Clearing it doesn't delete anything from Photos.") }
                .confirmationDialog("Clear Alpha's album?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear album", role: .destructive) { AlbumStore.shared.clear(); albumCount = 0; model.albumVersion += 1 }
                } message: { Text("Photos already saved to your library stay there.") }

                Section {
                    Text("Tap a person or object in the viewfinder to make it your subject; tap it again to clear. Press the Camera Control button or a volume button to take a photo, and slide on Camera Control to zoom.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("Tips") }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { spend = Spend.thisMonth }
        }
        .preferredColorScheme(.dark)
    }

    private func test() {
        testing = true
        testResult = ""
        Task { @MainActor in
            do { try await Planner.testKey(); testResult = "✓ Key works" }
            catch { testResult = "✗ \(error.localizedDescription)" }
            testing = false
            spend = Spend.thisMonth
        }
    }
}
