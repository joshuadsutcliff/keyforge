import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

struct AppSnippet: Codable, Identifiable, Equatable {
    var id: String { trigger }
    var trigger: String
    var expansion: String
}

struct SnippetsFilePayload: Codable {
    var schema_version: Int = 1
    var snippets: [AppSnippet]
}

struct SettingsFilePayload: Codable {
    var schema_version: Int = 1
    var show_number_row: Bool
    var height_scale: Double
    var theme_id: String
    var use_glass_backdrop: Bool
    var key_corner_radius: Double
    var key_spacing: Double
    var show_key_borders: Bool
    var keycap_style: String
    var show_telemetry_bar: Bool
    var custom_bg_hex: String
    var custom_key_hex: String
    var custom_special_hex: String
    var custom_text_hex: String
    var custom_accent_hex: String
    var trail_enabled: Bool
    var trail_style: String
    var trail_color_hex: String
    var trail_width: Double
    var flick_direction: String
    var show_sub_labels: Bool
    var show_key_popups: Bool
    var period_popup_symbols: [String]
    var adaptive_learning_enabled: Bool
    var contextual_grammar_enabled: Bool
    var reset_habits_epoch: Int
    var haptic_strength: String
    var one_handed_mode: String
    var languages_csv: String
    var ai_enabled: Bool
    var clipboard_capture_enabled: Bool
}

struct AgentConfigSnapshot: Codable {
    var enabled: Bool
    var consentAccepted: Bool
    var provider: String
    var baseURL: String
    var fastModel: String
    var deepModel: String
    var webhookURL: String
}

struct KeyForgeBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var jsonText: String

    init(jsonText: String) {
        self.jsonText = jsonText
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.jsonText = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(jsonText.utf8))
    }
}

extension Color {
    func toHexString() -> String {
        let ui = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#0A84FF" }
        return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    static func fromHex(_ hex: String, fallback: Color) -> Color {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else { return fallback }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

@main
struct KeyForgeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct LiveKeyboardPreviewCard: View {
    let themeID: String
    let keycapStyle: String
    let useGlass: Bool
    let cornerRadius: Double
    let keySpacing: Double
    let showBorders: Bool
    let showSubLabels: Bool
    let bgColor: Color
    let keyColor: Color
    let textColor: Color
    let accentColor: Color
    let trailEnabled: Bool
    let trailStyle: String
    let trailColor: Color
    let trailWidth: Double

    private var resolvedBg: Color {
        switch themeID {
        case "obsidian": return Color(red: 0.07, green: 0.08, blue: 0.10)
        case "nord": return Color(red: 0.18, green: 0.20, blue: 0.25)
        case "high_contrast": return .black
        case "custom": return bgColor
        default: return Color(uiColor: .secondarySystemBackground)
        }
    }

    private var resolvedKey: Color {
        switch themeID {
        case "obsidian": return Color(red: 0.14, green: 0.16, blue: 0.20)
        case "nord": return Color(red: 0.26, green: 0.30, blue: 0.37)
        case "high_contrast": return Color(white: 0.12)
        case "custom": return keyColor
        default: return Color(uiColor: .systemBackground)
        }
    }

    private var resolvedText: Color {
        switch themeID {
        case "obsidian", "nord", "high_contrast": return .white
        case "custom": return textColor
        default: return Color(uiColor: .label)
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(useGlass ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(resolvedBg))

            VStack(spacing: max(4, keySpacing)) {
                HStack(spacing: keySpacing) {
                    ForEach(Array(zip(["q", "w", "e", "r", "t", "y"], ["1", "2", "3", "4", "5", "6"])), id: \.0) { pair in
                        ZStack(alignment: .topTrailing) {
                            if keycapStyle == "mechanical_3d" {
                                RoundedRectangle(cornerRadius: cornerRadius)
                                    .fill(Color.black.opacity(0.45))
                                    .offset(y: 2.5)
                            }
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .fill(
                                    keycapStyle == "liquid_glass"
                                        ? AnyShapeStyle(resolvedKey.opacity(0.55))
                                        : AnyShapeStyle(LinearGradient(
                                            colors: [resolvedKey.opacity(1.0), resolvedKey.opacity(0.85)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: cornerRadius)
                                        .stroke(Color.white.opacity(keycapStyle == "flat_modern" ? (showBorders ? 0.25 : 0) : 0.20), lineWidth: 0.6)
                                )
                            Text(pair.0)
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(resolvedText)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            if showSubLabels {
                                Text(pair.1)
                                    .font(.system(size: 8, weight: .medium))
                                    .foregroundStyle(resolvedText.opacity(0.6))
                                    .padding(.top, 2)
                                    .padding(.trailing, 3)
                            }
                        }
                        .frame(height: 36)
                    }
                }
                HStack(spacing: keySpacing) {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(resolvedKey)
                        .overlay(Text("space").font(.caption).foregroundStyle(resolvedText))
                        .frame(height: 30)
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(resolvedKey)
                        .overlay(Text(".").font(.headline).foregroundStyle(resolvedText))
                        .frame(width: 34, height: 30)
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(themeID == "custom" ? accentColor : .blue)
                        .overlay(Text("return").font(.caption.bold()).foregroundStyle(.white))
                        .frame(width: 64, height: 30)
                }
            }
            .padding(8)

            if trailEnabled {
                Path { p in
                    p.move(to: CGPoint(x: 28, y: 26))
                    p.addQuadCurve(to: CGPoint(x: 155, y: 30), control: CGPoint(x: 92, y: 8))
                    p.addQuadCurve(to: CGPoint(x: 255, y: 24), control: CGPoint(x: 210, y: 48))
                }
                .stroke(
                    trailStyle == "gradient"
                        ? AnyShapeStyle(LinearGradient(colors: [.cyan, trailColor, .purple], startPoint: .leading, endPoint: .trailing))
                        : AnyShapeStyle(trailColor),
                    style: StrokeStyle(
                        lineWidth: trailWidth,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: trailStyle == "dashed" ? [trailWidth * 1.6, trailWidth * 1.2] : []
                    )
                )
                .shadow(color: trailStyle == "neon" ? trailColor : .clear, radius: trailStyle == "neon" ? trailWidth * 1.4 : 0)
            }
        }
        .frame(height: 92)
    }
}

struct ContentView: View {
    @State private var showNumberRow = true
    @State private var heightScale: Double = 1.0
    @State private var themeID = "obsidian"
    @State private var keycapStyle = "mechanical_3d"
    @State private var showTelemetryBar = false
    @State private var useGlassBackdrop = false
    @State private var keyCornerRadius: Double = 7.0
    @State private var keySpacing: Double = 4.5
    @State private var showKeyBorders = true

    @State private var customBgColor = Color(red: 0.07, green: 0.08, blue: 0.10)
    @State private var customKeyColor = Color(red: 0.14, green: 0.16, blue: 0.20)
    @State private var customSpecialColor = Color(red: 0.10, green: 0.12, blue: 0.15)
    @State private var customTextColor = Color.white
    @State private var customAccentColor = Color.cyan

    @State private var trailEnabled = true
    @State private var trailStyle = "neon"
    @State private var trailColor = Color.cyan
    @State private var trailWidth: Double = 6.0

    @State private var flickDirection = "up"
    @State private var showSubLabels = true
    @State private var showKeyPopups = true
    @State private var periodSymbolsText = ". , ? ! * - / @ #"
    @State private var adaptiveLearningEnabled = true
    @State private var contextualGrammarEnabled = true
    @State private var resetHabitsEpoch = 0

    @StateObject private var dictManager = DictionarySourceManager()
    @State private var newDictName = ""
    @State private var newDictURL = ""
    @State private var showWordlistImporter = false

    @State private var hapticStrength = "light"
    @State private var oneHandedMode = "off"

    @State private var testTypingText = ""
    @State private var isKeyboardEnabled = false
    @State private var showQuickTips = false

    @State private var aiEnabled = false
    @State private var aiConsentAccepted = false
    @State private var aiProvider = "openai"
    @State private var aiBaseURL = "https://api.openai.com/v1/chat/completions"
    @State private var aiFastModel = "gpt-4o-mini"
    @State private var aiDeepModel = "gpt-4o"
    @State private var aiWebhookURL = ""
    @State private var aiAPIKey = KeyForgeKeychain.load(account: "ai_api_key") ?? ""
    @State private var aiWebhookToken = KeyForgeKeychain.load(account: "ai_webhook_token") ?? ""
    @State private var hasSavedWebhookToken = !(KeyForgeKeychain.load(account: "ai_webhook_token") ?? "").isEmpty

    @State private var clipboardEnabled = false
    @State private var giphyAPIKey = KeyForgeKeychain.load(account: "giphy_api_key") ?? ""

    @State private var snippets: [AppSnippet] = [
        AppSnippet(trigger: "//shrug", expansion: "¯\\_(ツ)_/¯"),
        AppSnippet(trigger: "//table", expansion: "| Col 1 | Col 2 |\n|---|---|\n|  |  |")
    ]
    @State private var newTrigger = ""
    @State private var newExpansion = ""

    @State private var statusMessage = "Ready. Enable KeyForge in iOS Settings > General > Keyboard > Keyboards."
    @State private var didLoadSnapshots = false
    @State private var isHydratingSnapshots = false
    @State private var saveTask: Task<Void, Never>?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDoc = KeyForgeBackupDocument(jsonText: "{}")

    private let appGroupID = "group.com.joshuasutcliff.keyforge"

    var body: some View {
        NavigationStack {
            Form {
                Section("Setup & Test Sandbox") {
                    HStack(spacing: 8) {
                        Image(systemName: isKeyboardEnabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(isKeyboardEnabled ? .green : .orange)
                        Text(isKeyboardEnabled ? "KeyForge Enabled" : "Not Yet Added in iOS Settings")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isKeyboardEnabled ? .green : .orange)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Open Settings > General > Keyboard > Keyboards > Add New Keyboard > KeyForge.")
                        Text("2. Tap KeyForge in the keyboard list and optionally enable Allow Full Access for GIF, Wikipedia Search, AI, and Clipboard tools.")
                        Text("3. Tap the box below and switch using the globe key to test typing and swiping.")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }

                    TextField("Tap here to test KeyForge...", text: $testTypingText, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)

                    DisclosureGroup("Quick Shortcuts & Tips", isExpanded: $showQuickTips) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("• Inline math & conversions: type =42*12 and tap the result bar.")
                            Text("• Instant snippets: type //iso, //date, //time, //now, or custom triggers.")
                            Text("• Per-key flick symbols: swipe up or down on keys for secondary numbers and symbols.")
                            Text("• Punctuation popup: press and hold the . key for quick symbols.")
                            Text("• Trackpad cursor: slide horizontally across the spacebar to move the cursor.")
                            Text("• Word delete: swipe left from Backspace to delete the previous word.")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    }

                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Appearance Studio (Live Apply)") {
                    LiveKeyboardPreviewCard(
                        themeID: themeID,
                        keycapStyle: keycapStyle,
                        useGlass: useGlassBackdrop,
                        cornerRadius: keyCornerRadius,
                        keySpacing: keySpacing,
                        showBorders: showKeyBorders,
                        showSubLabels: showSubLabels,
                        bgColor: customBgColor,
                        keyColor: customKeyColor,
                        textColor: customTextColor,
                        accentColor: customAccentColor,
                        trailEnabled: trailEnabled,
                        trailStyle: trailStyle,
                        trailColor: trailColor,
                        trailWidth: trailWidth
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))

                    Picker("Keycap Style", selection: $keycapStyle) {
                        Text("Mechanical 3D").tag("mechanical_3d")
                        Text("Liquid Glass").tag("liquid_glass")
                        Text("Flat Modern").tag("flat_modern")
                    }
                    .onChange(of: keycapStyle) { _, _ in scheduleDebouncedSave() }

                    Picker("Theme Preset", selection: $themeID) {
                        Text("System").tag("system")
                        Text("Obsidian").tag("obsidian")
                        Text("Nord").tag("nord")
                        Text("High Contrast (WCAG)").tag("high_contrast")
                        Text("Custom Palette").tag("custom")
                    }
                    .onChange(of: themeID) { _, _ in scheduleDebouncedSave() }

                    if themeID == "custom" {
                        ColorPicker("Keyboard Backdrop", selection: $customBgColor, supportsOpacity: false)
                            .onChange(of: customBgColor) { _, _ in scheduleDebouncedSave() }
                        ColorPicker("Keycap Fill", selection: $customKeyColor, supportsOpacity: false)
                            .onChange(of: customKeyColor) { _, _ in scheduleDebouncedSave() }
                        ColorPicker("Special Key Fill", selection: $customSpecialColor, supportsOpacity: false)
                            .onChange(of: customSpecialColor) { _, _ in scheduleDebouncedSave() }
                        ColorPicker("Key Text", selection: $customTextColor, supportsOpacity: false)
                            .onChange(of: customTextColor) { _, _ in scheduleDebouncedSave() }
                        ColorPicker("Accent / Return Key", selection: $customAccentColor, supportsOpacity: false)
                            .onChange(of: customAccentColor) { _, _ in scheduleDebouncedSave() }
                    }

                    Toggle("Translucent iOS Glass Backdrop", isOn: $useGlassBackdrop)
                        .onChange(of: useGlassBackdrop) { _, _ in scheduleDebouncedSave() }
                    Toggle("Subtle Keycap Borders", isOn: $showKeyBorders)
                        .onChange(of: showKeyBorders) { _, _ in scheduleDebouncedSave() }
                    Toggle("Animated Keycap Press Popups", isOn: $showKeyPopups)
                        .onChange(of: showKeyPopups) { _, _ in scheduleDebouncedSave() }
                    Toggle("Show Performance Telemetry Bar", isOn: $showTelemetryBar)
                        .onChange(of: showTelemetryBar) { _, _ in scheduleDebouncedSave() }
                    VStack(alignment: .leading) {
                        Text("Key Corner Radius: \(Int(keyCornerRadius)) pt")
                        Slider(value: $keyCornerRadius, in: 0...14, step: 1)
                            .onChange(of: keyCornerRadius) { _, _ in scheduleDebouncedSave() }
                    }
                    VStack(alignment: .leading) {
                        Text("Key Spacing: \(Int(keySpacing)) pt")
                        Slider(value: $keySpacing, in: 2...8, step: 1)
                            .onChange(of: keySpacing) { _, _ in scheduleDebouncedSave() }
                    }
                    Button("Reset Appearance to Defaults", role: .destructive) {
                        themeID = "obsidian"
                        keycapStyle = "mechanical_3d"
                        showTelemetryBar = false
                        useGlassBackdrop = false
                        keyCornerRadius = 7.0
                        keySpacing = 4.5
                        showKeyBorders = true
                        writeAtomicSnapshots()
                    }
                }

                Section("Swipe Trail Animation") {
                    Toggle("Show Swipe Trail", isOn: $trailEnabled)
                        .onChange(of: trailEnabled) { _, _ in scheduleDebouncedSave() }
                    Picker("Trail Style", selection: $trailStyle) {
                        Text("Neon Glow").tag("neon")
                        Text("Tapered Ribbon").tag("ribbon")
                        Text("Gradient Spectrum").tag("gradient")
                        Text("Dashed").tag("dashed")
                    }
                    .onChange(of: trailStyle) { _, _ in scheduleDebouncedSave() }
                    ColorPicker("Trail Color", selection: $trailColor, supportsOpacity: false)
                        .onChange(of: trailColor) { _, _ in scheduleDebouncedSave() }
                    VStack(alignment: .leading) {
                        Text("Trail Width: \(Int(trailWidth)) pt")
                        Slider(value: $trailWidth, in: 3...12, step: 1)
                            .onChange(of: trailWidth) { _, _ in scheduleDebouncedSave() }
                    }
                    Button("Reset Trail to Defaults", role: .destructive) {
                        trailEnabled = true
                        trailStyle = "neon"
                        trailColor = .cyan
                        trailWidth = 6.0
                        writeAtomicSnapshots()
                    }
                }

                Section("Quick Symbols and Per-Key Flick") {
                    Picker("Per-Key Flick Gesture", selection: $flickDirection) {
                        Text("Swipe Up on Key").tag("up")
                        Text("Swipe Down on Key").tag("down")
                        Text("Off (Long-Press Only)").tag("off")
                    }
                    .onChange(of: flickDirection) { _, _ in scheduleDebouncedSave() }

                    Toggle("Show Secondary Symbol Sub-Labels", isOn: $showSubLabels)
                        .onChange(of: showSubLabels) { _, _ in scheduleDebouncedSave() }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Press-and-Hold '.' Popup Symbols (space-separated)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(". , ? ! * - / @ #", text: $periodSymbolsText)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: periodSymbolsText) { _, _ in scheduleDebouncedSave() }
                    }

                    Button("Reset Quick Symbols to Defaults", role: .destructive) {
                        flickDirection = "up"
                        showSubLabels = true
                        periodSymbolsText = ". , ? ! * - / @ #"
                        writeAtomicSnapshots()
                    }
                }

                Section("Layout and Ergonomics") {
                    Toggle("Persistent Number Row", isOn: $showNumberRow)
                        .onChange(of: showNumberRow) { _, _ in scheduleDebouncedSave() }
                    VStack(alignment: .leading) {
                        Text("Height Scale: \(heightScale, specifier: "%.2f")x")
                        Slider(value: $heightScale, in: 0.85...1.25, step: 0.05)
                            .onChange(of: heightScale) { _, _ in scheduleDebouncedSave() }
                    }
                    Picker("Haptics", selection: $hapticStrength) {
                        Text("Off").tag("off")
                        Text("Light").tag("light")
                        Text("Medium").tag("medium")
                    }
                    .onChange(of: hapticStrength) { _, _ in scheduleDebouncedSave() }

                    Picker("One-Handed Mode", selection: $oneHandedMode) {
                        Text("Off").tag("off")
                        Text("Left Thumb").tag("left")
                        Text("Right Thumb").tag("right")
                    }
                    .onChange(of: oneHandedMode) { _, _ in scheduleDebouncedSave() }

                    Button("Reset Layout to Defaults", role: .destructive) {
                        showNumberRow = true
                        heightScale = 1.0
                        hapticStrength = "light"
                        oneHandedMode = "off"
                        writeAtomicSnapshots()
                    }
                }

                Section("Dictionary Sources (Pi-Hole-Style Word Lists)") {
                    Text(dictManager.lastSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(dictManager.sources) { src in
                        Toggle(isOn: Binding(
                            get: { src.enabled },
                            set: { _ in dictManager.toggleSource(id: src.id) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(src.name).font(.subheadline.weight(.medium))
                                Text(src.wordCount > 0 ? "\(src.wordCount) words · \(src.urlString)" : src.urlString)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .onDelete { offsets in
                        dictManager.removeSources(at: offsets)
                    }

                    TextField("List name (e.g. Medical Terms)", text: $newDictName)
                    TextField("HTTPS wordlist URL (.txt)", text: $newDictURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add HTTPS Wordlist Source") {
                        if let err = dictManager.addCustomURL(name: newDictName, urlString: newDictURL) {
                            statusMessage = err
                        } else {
                            newDictName = ""
                            newDictURL = ""
                            statusMessage = "Added dictionary source. Tap Update & Compile Lists."
                        }
                    }
                    Button(dictManager.isUpdating ? "Updating & Compiling..." : "Update & Compile Lists") {
                        Task {
                            await dictManager.updateAndCompileAll()
                        }
                    }
                    .disabled(dictManager.isUpdating)

                    Button("Import Local .txt Wordlist") {
                        showWordlistImporter = true
                    }
                    Button("Reset to Built-In 45k Dictionary", role: .destructive) {
                        dictManager.resetToBuiltInDictionary()
                    }
                }

                Section("Languages (Offline)") {
                    Label("English (en) active. Additional language packs coming in v1.1.", systemImage: "globe")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section("Optional BYOK AI and MCP (Off by Default)") {
                    Toggle("Enable Optional AI Panel", isOn: $aiEnabled)
                        .onChange(of: aiEnabled) { _, _ in scheduleDebouncedSave() }
                    Toggle("I consent to sending explicitly triggered text to my chosen HTTPS provider", isOn: $aiConsentAccepted)
                        .onChange(of: aiConsentAccepted) { _, _ in scheduleDebouncedSave() }
                    Picker("Provider", selection: $aiProvider) {
                        Text("OpenAI").tag("openai")
                        Text("Anthropic").tag("anthropic")
                        Text("OpenRouter").tag("openrouter")
                        Text("Self-Hosted HTTPS").tag("custom_https")
                    }
                    .onChange(of: aiProvider) { _, newProvider in
                        guard didLoadSnapshots, !isHydratingSnapshots else { return }
                        switch newProvider {
                        case "openai":
                            aiBaseURL = "https://api.openai.com/v1/chat/completions"
                            aiFastModel = "gpt-4o-mini"
                            aiDeepModel = "gpt-4o"
                        case "anthropic":
                            aiBaseURL = "https://api.anthropic.com/v1/messages"
                            aiFastModel = "claude-3-5-haiku-latest"
                            aiDeepModel = "claude-3-5-sonnet-latest"
                        case "openrouter":
                            aiBaseURL = "https://openrouter.ai/api/v1/chat/completions"
                            aiFastModel = "openai/gpt-4o-mini"
                            aiDeepModel = "anthropic/claude-3.5-sonnet"
                        default:
                            break
                        }
                        scheduleDebouncedSave()
                    }
                    TextField("HTTPS Endpoint URL", text: $aiBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: aiBaseURL) { _, _ in scheduleDebouncedSave() }
                    TextField("Fast Model", text: $aiFastModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: aiFastModel) { _, _ in scheduleDebouncedSave() }
                    TextField("Deep Model", text: $aiDeepModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: aiDeepModel) { _, _ in scheduleDebouncedSave() }
                    TextField("Optional Slash-Command HTTPS Webhook/MCP URL", text: $aiWebhookURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: aiWebhookURL) { _, _ in scheduleDebouncedSave() }
                    SecureField("Optional Webhook Bearer Token (stored in iOS Keychain)", text: $aiWebhookToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Label(
                            hasSavedWebhookToken ? "Webhook token saved" : "No webhook token saved",
                            systemImage: hasSavedWebhookToken ? "checkmark.shield.fill" : "shield"
                        )
                        .font(.caption)
                        .foregroundStyle(hasSavedWebhookToken ? .green : .secondary)
                        Spacer()
                        Button("Save Token") {
                            let trimmed = aiWebhookToken.trimmingCharacters(in: .whitespacesAndNewlines)
                            let ok = KeyForgeKeychain.save(account: "ai_webhook_token", value: trimmed)
                            if ok {
                                aiWebhookToken = trimmed
                                hasSavedWebhookToken = !trimmed.isEmpty
                                statusMessage = trimmed.isEmpty
                                    ? "Cleared Webhook Bearer Token from iOS Keychain."
                                    : "Saved Webhook Bearer Token to iOS Keychain."
                            } else {
                                statusMessage = "Keychain save failed."
                            }
                        }
                        .buttonStyle(.bordered)
                        Button("Clear", role: .destructive) {
                            let ok = KeyForgeKeychain.delete(account: "ai_webhook_token")
                            if ok {
                                aiWebhookToken = ""
                                hasSavedWebhookToken = false
                                statusMessage = "Cleared Webhook Bearer Token from iOS Keychain."
                            } else {
                                statusMessage = "Keychain clear failed."
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!hasSavedWebhookToken && aiWebhookToken.isEmpty)
                    }
                    SecureField("API Key (stored in iOS Keychain)", text: $aiAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save AI Key to Keychain") {
                        let ok = KeyForgeKeychain.save(account: "ai_api_key", value: aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))
                        statusMessage = ok ? "Saved AI API key to iOS Keychain." : "Keychain save failed."
                    }
                }

                Section("Media (Optional BYOK GIF Key)") {
                    SecureField("Optional Giphy API Key (stored in iOS Keychain)", text: $giphyAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save GIF Key to Keychain") {
                        let ok = KeyForgeKeychain.save(account: "giphy_api_key", value: giphyAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))
                        statusMessage = ok ? "Saved GIF API key to iOS Keychain." : "Keychain save failed."
                    }
                }

                Section("Power-User Controls") {
                    Toggle("Contextual Grammar & Auto-Repair", isOn: $contextualGrammarEnabled)
                        .onChange(of: contextualGrammarEnabled) { _, _ in scheduleDebouncedSave() }
                    Toggle("Personal Adaptive Learning (On-Device)", isOn: $adaptiveLearningEnabled)
                        .onChange(of: adaptiveLearningEnabled) { _, _ in scheduleDebouncedSave() }
                    Text("Learns your word transitions, thumb tap drift, and personal swipe paths locally. Disabled automatically in password fields and Raw Code Mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Reset Learned Habits", role: .destructive) {
                        resetHabitsEpoch = Int(Date().timeIntervalSince1970)
                        writeAtomicSnapshots()
                        statusMessage = "Scheduled habit reset on next keyboard open."
                    }
                    Toggle("Explicit Clipboard Capture (Requires Full Access)", isOn: $clipboardEnabled)
                        .onChange(of: clipboardEnabled) { _, _ in scheduleDebouncedSave() }
                    Button("Reset Controls to Defaults", role: .destructive) {
                        adaptiveLearningEnabled = true
                        contextualGrammarEnabled = true
                        clipboardEnabled = false
                        aiEnabled = false
                        aiConsentAccepted = false
                        writeAtomicSnapshots()
                    }
                }

                Section("Text Expansion Snippets (Offline)") {
                    Text("Built-in triggers: //iso, //date, //time, //now. Use {date} or {time} inside custom snippets.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(snippets) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.trigger).font(.headline.monospaced())
                            Text(item.expansion).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        snippets.remove(atOffsets: offsets)
                        writeAtomicSnapshots()
                    }
                    TextField("Trigger (e.g. //addr)", text: $newTrigger)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Expansion text", text: $newExpansion)
                    Button("Add Snippet") {
                        let rawTrigger = newTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
                        let e = newExpansion.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !rawTrigger.isEmpty, !e.isEmpty else { return }
                        let t = rawTrigger.hasPrefix("//") ? rawTrigger : "//\(rawTrigger)"
                        guard t.count > 2 else { return }
                        snippets.removeAll { $0.trigger == t }
                        snippets.append(AppSnippet(trigger: t, expansion: e))
                        newTrigger = ""
                        newExpansion = ""
                        writeAtomicSnapshots()
                    }
                }

                Section("Backup and Restore") {
                    Button("Export Snippets JSON") {
                        let payload = SnippetsFilePayload(snippets: snippets)
                        if let data = try? JSONEncoder().encode(payload),
                           let str = String(data: data, encoding: .utf8) {
                            exportDoc = KeyForgeBackupDocument(jsonText: str)
                            showExporter = true
                        }
                    }
                    Button("Import Snippets JSON") {
                        showImporter = true
                    }
                }

                Section("Privacy & Support") {
                    if let privacyURL = URL(string: "https://github.com/joshuadsutcliff/keyforge/blob/main/PRIVACY.md") {
                        Link(destination: privacyURL) {
                            Label("Privacy Policy", systemImage: "hand.raised.fill")
                        }
                    }
                    if let supportURL = URL(string: "https://github.com/joshuadsutcliff/keyforge/issues") {
                        Link(destination: supportURL) {
                            Label("Support & Issue Tracker", systemImage: "questionmark.circle")
                        }
                    }
                    Text("KeyForge runs offline by default and collects zero telemetry or keystroke logs. Optional third-party services (Wikipedia, Giphy, and your user-configured AI provider) are only contacted when Allow Full Access is ON and you explicitly tap those tools.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("KeyForge")
            .fileExporter(
                isPresented: $showExporter,
                document: exportDoc,
                contentType: .json,
                defaultFilename: "keyforge-snippets.json"
            ) { result in
                switch result {
                case .success: statusMessage = "Exported snippets JSON."
                case .failure(let err): statusMessage = "Export failed: \(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showWordlistImporter,
                allowedContentTypes: [.plainText]
            ) { result in
                switch result {
                case .success(let url):
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    if let text = try? String(contentsOf: url, encoding: .utf8) {
                        dictManager.importLocalWordlist(text: text, name: url.lastPathComponent)
                    } else {
                        statusMessage = "Could not read UTF-8 wordlist file."
                    }
                case .failure(let err):
                    statusMessage = "Wordlist import failed: \(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json]
            ) { result in
                switch result {
                case .success(let url):
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let parsed = try? JSONDecoder().decode(SnippetsFilePayload.self, from: data) {
                        let deduped = Self.deduplicateSnippets(parsed.snippets)
                        snippets = deduped
                        writeAtomicSnapshots()
                        statusMessage = "Imported \(deduped.count) snippets."
                    } else {
                        statusMessage = "Import failed: invalid snippets JSON."
                    }
                case .failure(let err):
                    statusMessage = "Import failed: \(err.localizedDescription)"
                }
            }
            .onAppear {
                refreshKeyboardEnabledStatus()
                loadAtomicSnapshots()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                refreshKeyboardEnabledStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextInputMode.currentInputModeDidChangeNotification)) { _ in
                refreshKeyboardEnabledStatus()
            }
        }
    }

    private func loadAtomicSnapshots() {
        guard !didLoadSnapshots else { return }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            didLoadSnapshots = true
            statusMessage = "App Group unavailable in this signing environment."
            return
        }
        let dir = container.appendingPathComponent("Snapshots", isDirectory: true)
        let settingsURL = dir.appendingPathComponent("settings-snapshot.json")
        let agentURL = dir.appendingPathComponent("agent-snapshot.json")
        let snippetsURL = dir.appendingPathComponent("snippets-snapshot.json")

        isHydratingSnapshots = true
        defer {
            didLoadSnapshots = true
            DispatchQueue.main.async {
                isHydratingSnapshots = false
            }
        }

        if let agentData = try? Data(contentsOf: agentURL),
           let agent = try? JSONDecoder().decode(AgentConfigSnapshot.self, from: agentData) {
            aiEnabled = agent.enabled
            aiConsentAccepted = agent.consentAccepted
            aiProvider = agent.provider
            aiBaseURL = agent.baseURL
            aiFastModel = agent.fastModel
            aiDeepModel = agent.deepModel
            aiWebhookURL = agent.webhookURL
        }

        if let snippetData = try? Data(contentsOf: snippetsURL),
           let parsedSnippets = try? JSONDecoder().decode(SnippetsFilePayload.self, from: snippetData) {
            snippets = Self.deduplicateSnippets(parsedSnippets.snippets)
        }

        if FileManager.default.fileExists(atPath: settingsURL.path) {
            if let settingsData = try? Data(contentsOf: settingsURL),
               let s = try? JSONDecoder().decode(SettingsFilePayload.self, from: settingsData) {
                showNumberRow = s.show_number_row
                heightScale = s.height_scale
                themeID = s.theme_id
                useGlassBackdrop = s.use_glass_backdrop
                keyCornerRadius = s.key_corner_radius
                keySpacing = s.key_spacing
                showKeyBorders = s.show_key_borders
                keycapStyle = s.keycap_style
                showTelemetryBar = s.show_telemetry_bar
                customBgColor = Color.fromHex(s.custom_bg_hex, fallback: customBgColor)
                customKeyColor = Color.fromHex(s.custom_key_hex, fallback: customKeyColor)
                customSpecialColor = Color.fromHex(s.custom_special_hex, fallback: customSpecialColor)
                customTextColor = Color.fromHex(s.custom_text_hex, fallback: customTextColor)
                customAccentColor = Color.fromHex(s.custom_accent_hex, fallback: customAccentColor)
                trailEnabled = s.trail_enabled
                trailStyle = s.trail_style
                trailColor = Color.fromHex(s.trail_color_hex, fallback: trailColor)
                trailWidth = s.trail_width
                flickDirection = s.flick_direction
                showSubLabels = s.show_sub_labels
                showKeyPopups = s.show_key_popups
                if !s.period_popup_symbols.isEmpty {
                    periodSymbolsText = s.period_popup_symbols.joined(separator: " ")
                }
                adaptiveLearningEnabled = s.adaptive_learning_enabled
                contextualGrammarEnabled = s.contextual_grammar_enabled
                resetHabitsEpoch = s.reset_habits_epoch
                hapticStrength = s.haptic_strength
                oneHandedMode = s.one_handed_mode
                aiEnabled = s.ai_enabled
                clipboardEnabled = s.clipboard_capture_enabled
            }
        } else {
            writeAtomicSnapshots()
        }
    }

    private func scheduleDebouncedSave() {
        guard didLoadSnapshots, !isHydratingSnapshots else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            writeAtomicSnapshots()
        }
    }

    private func writeAtomicSnapshots() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            statusMessage = "App Group unavailable in this signing environment."
            return
        }
        let dir = container.appendingPathComponent("Snapshots", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let languagesCSV = "en"

            let parsedPopupSymbols = periodSymbolsText
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)

            let settings = SettingsFilePayload(
                show_number_row: showNumberRow,
                height_scale: heightScale,
                theme_id: themeID,
                use_glass_backdrop: useGlassBackdrop,
                key_corner_radius: keyCornerRadius,
                key_spacing: keySpacing,
                show_key_borders: showKeyBorders,
                keycap_style: keycapStyle,
                show_telemetry_bar: showTelemetryBar,
                custom_bg_hex: customBgColor.toHexString(),
                custom_key_hex: customKeyColor.toHexString(),
                custom_special_hex: customSpecialColor.toHexString(),
                custom_text_hex: customTextColor.toHexString(),
                custom_accent_hex: customAccentColor.toHexString(),
                trail_enabled: trailEnabled,
                trail_style: trailStyle,
                trail_color_hex: trailColor.toHexString(),
                trail_width: trailWidth,
                flick_direction: flickDirection,
                show_sub_labels: showSubLabels,
                show_key_popups: showKeyPopups,
                period_popup_symbols: parsedPopupSymbols.isEmpty ? [".", ",", "?", "!", "*"] : parsedPopupSymbols,
                adaptive_learning_enabled: adaptiveLearningEnabled,
                contextual_grammar_enabled: contextualGrammarEnabled,
                reset_habits_epoch: resetHabitsEpoch,
                haptic_strength: hapticStrength,
                one_handed_mode: oneHandedMode,
                languages_csv: languagesCSV,
                ai_enabled: aiEnabled,
                clipboard_capture_enabled: clipboardEnabled
            )
            let settingsData = try JSONEncoder().encode(settings)
            try settingsData.write(
                to: dir.appendingPathComponent("settings-snapshot.json"),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )

            let agentSnapshot = AgentConfigSnapshot(
                enabled: aiEnabled,
                consentAccepted: aiConsentAccepted,
                provider: aiProvider,
                baseURL: aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                fastModel: aiFastModel.trimmingCharacters(in: .whitespacesAndNewlines),
                deepModel: aiDeepModel.trimmingCharacters(in: .whitespacesAndNewlines),
                webhookURL: aiWebhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            let agentData = try JSONEncoder().encode(agentSnapshot)
            try agentData.write(
                to: dir.appendingPathComponent("agent-snapshot.json"),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )

            let snippetPayload = SnippetsFilePayload(snippets: snippets)
            let snippetData = try JSONEncoder().encode(snippetPayload)
            try snippetData.write(
                to: dir.appendingPathComponent("snippets-snapshot.json"),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            statusMessage = "Saved atomic snapshots to App Group."
        } catch {
            statusMessage = "Snapshot write failed: \(error.localizedDescription)"
        }
    }

    private func refreshKeyboardEnabledStatus() {
        let targetPrefix = "com.joshuasutcliff.keyforge"
        isKeyboardEnabled = UITextInputMode.activeInputModes.contains { mode in
            if mode.responds(to: NSSelectorFromString("identifier")),
               let identifier = mode.value(forKey: "identifier") as? String,
               identifier.contains(targetPrefix) {
                return true
            }
            return String(describing: mode).contains(targetPrefix)
        }
    }

    private static func deduplicateSnippets(_ incoming: [AppSnippet]) -> [AppSnippet] {
        var seen = Set<String>()
        var result: [AppSnippet] = []
        for item in incoming {
            let trigger = item.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let expansion = item.expansion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty, !expansion.isEmpty else { continue }
            if seen.insert(trigger).inserted {
                result.append(AppSnippet(trigger: trigger, expansion: expansion))
            } else if let idx = result.firstIndex(where: { $0.trigger == trigger }) {
                result[idx] = AppSnippet(trigger: trigger, expansion: expansion)
            }
        }
        return result
    }

    static func verifyPackSHA256(data: Data, expectedHex: String) -> Bool {
        let digest = SHA256.hash(data: data)
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        return actual.caseInsensitiveCompare(expectedHex.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }
}
