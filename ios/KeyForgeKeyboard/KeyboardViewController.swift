import UIKit
import GameController
import UniformTypeIdentifiers
import os
import os.signpost
import Darwin
import KeyForgeFFI

private final class EngineBox: @unchecked Sendable {
    let pointer: OpaquePointer

    init?() {
        guard let ptr = kf_engine_create() else { return nil }
        self.pointer = ptr
    }

    deinit {
        kf_engine_destroy(pointer)
    }
}

private struct SuggestionPayload: Decodable {
    let candidates: [String]
    let should_autocorrect: Bool
}

private struct EmojiMatchPayload: Decodable {
    let glyph: String
    let name: String
}

private struct LocalSettings: Decodable {
    let schema_version: Int?
    let show_number_row: Bool?
    let height_scale: Double?
    let theme_id: String?
    let haptic_strength: String?
    let one_handed_mode: String?
    let languages_csv: String?
    let use_glass_backdrop: Bool?
    let key_corner_radius: Double?
    let key_spacing: Double?
    let show_key_borders: Bool?
    let keycap_style: String?
    let show_telemetry_bar: Bool?
    let custom_bg_hex: String?
    let custom_key_hex: String?
    let custom_special_hex: String?
    let custom_text_hex: String?
    let custom_accent_hex: String?
    let trail_enabled: Bool?
    let trail_style: String?
    let trail_color_hex: String?
    let trail_width: Double?
    let flick_direction: String?
    let show_sub_labels: Bool?
    let show_key_popups: Bool?
    let period_popup_symbols: [String]?
    let adaptive_learning_enabled: Bool?
    let contextual_grammar_enabled: Bool?
    let clipboard_capture_enabled: Bool?
    let reset_habits_epoch: Int?
}

private enum LocalEdit {
    case autocorrect(raw: String, replaced: String)
    case swipeDelete(deleted: String)
}

private enum KeyboardMode {
    case letters
    case symbols
    case symbolsMore
    case devCode
}

private enum ActivePanel {
    case keyboard
    case emoji
    case clipboard
    case search
    case gif
    case ai
}

/// Phase 2 KeyForge iOS Keyboard Extension.
///
/// Main-actor UIKit shell over Rust `KeyForgeFFI` (`keyforge-core`, `keyforge-lm`, `keyforge-utils`).
final class KeyboardViewController: UIInputViewController, UIGestureRecognizerDelegate {
    private static let log = OSLog(subsystem: "com.joshuasutcliff.keyforge.keyboard", category: "Lifecycle")
    private let appGroupID = "group.com.joshuasutcliff.keyforge"

    private var engineBox: EngineBox?
    private let clipboardStore = ClipboardStore()
    private let referenceSearch = ReferenceSearchClient()
    private let gifClient = GifSearchClient()
    private let agentClient = AgentClient()
    private var agentConfig = AgentConfig()
    private var languagesCSV = "en"
    private var activeNetworkTask: Task<Void, Never>?
    private var backspaceRepeatTask: Task<Void, Never>?
    private var networkRevision: Int = 0
    private var launchSignpostID: OSSignpostID = .invalid
    private var didRecordFirstPaint = false

    // Layout, theme, haptics, trail, flick, and input state
    private var showNumberRow = true
    private var heightScale: CGFloat = 1.0
    private var theme: KeyboardTheme = .resolve("system")
    private var useGlassBackdrop = false
    private var keyCornerRadius: CGFloat = 7.0
    private var keySpacing: CGFloat = 4.5
    private var showKeyBorders = false
    private var keycapStyle = "mechanical_3d"
    private var showTelemetryBar = false
    private var trailEnabled = true
    private var trailStyle = "neon"
    private var trailColor: UIColor = .systemBlue
    private var trailWidth: CGFloat = 6.0
    private var flickDirection = "up"
    private var showSubLabels = true
    private var showKeyPopups = true
    private var periodPopupSymbols: [String] = [".", ",", "?", "!", "*", "-", "/", "@", "#"]
    private var adaptiveLearningEnabled = true
    private var contextualGrammarEnabled = true
    private var clipboardCaptureEnabled = true
    private var pendingResetHabitsEpoch: Int = 0
    private var hapticStrength: String = "light"
    private var oneHandedMode: String = "off"
    private var hapticGenerator: UIImpactFeedbackGenerator?
    private var isShiftActive = false
    private var isCapsLock = false
    private var keyboardMode: KeyboardMode = .letters
    private var activePanel: ActivePanel = .keyboard
    private var isRawCodeMode = false
    private var isEditToolbarVisible = false
    private var lastAppliedKeyboardType: UIKeyboardType?
    private var lastSpaceTime: TimeInterval = 0

    // Smart typing, inline utilities & extension-local undo ring
    private var lastAutocorrect: (raw: String, replaced: String)?
    private var suppressedAutocorrectWord: String?
    private var lastSwipedInsert: (word: String, fullText: String, alternatives: [String], xs: [Float], ys: [Float], prevWord: String)?
    private var retroRepairCandidate: (prev2: String, chosen: String, alt: String)?
    private var pendingSwipeRecovery: (alternatives: [String], xs: [Float], ys: [Float], prevWord: String)?
    private var lastSwipeDeletedWord: String?
    private var didInsertAutoSpace = false
    private var pendingCalcResult: String?
    private var pendingExpansion: (trigger: String, expansion: String)?
    private var localUndoRing: [LocalEdit] = []
    private var currentCandidates: [String] = []
    private var shouldAutocorrectCurrent = false

    // Swipe path & per-key flick tracking
    private var swipePointsX: [Float] = []
    private var swipePointsY: [Float] = []
    private var swipeStartPoint: CGPoint = .zero
    private var swipeOriginLetter: String?
    private var swipeOriginSecondarySymbol: String?
    private var isPerKeyFlickActive = false
    private var isWordSwipeActive = false
    private var spaceDragAccumulator: CGFloat = 0

    // UI references
    private var rootHeightConstraint: NSLayoutConstraint?
    private var didInstallControlWidthConstraints = false
    private var lastSettingsMtime: Date?
    private var lastCustomDictMtime: Date?
    private var inlineActionOverlay: UIView?
    private let suggestionBar = UIStackView()
    private var suggestionButtons: [UIButton] = []
    private let editToolbar = UIStackView()
    private let numberRowStack = UIStackView()
    private let keyGridContainer = UIView()
    private let keyGridStack = UIStackView()
    private var letterButtons: [(button: UIButton, base: String)] = []
    private let swipeTrailView = SwipeTrailView()
    private let keyPopPreview = KeyPopPreviewView()
    private var symbolPopupView: SymbolPopupView?
    private let utilityPanelStack = UIStackView()
    private let globeButton = UIButton(type: .system)
    private let returnButton = UIButton(type: .system)
    private let shiftButton = UIButton(type: .system)
    private let layerButton = UIButton(type: .system)
    private let devModeButton = UIButton(type: .system)
    private let statusLabel = UILabel()

    private let longPressSymbols: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "$", "f": "%", "g": "&",
        "h": "-", "j": "+", "k": "(", "l": ")",
        "z": "*", "x": "\"", "c": "'", "v": ":", "b": ";",
        "n": "!", "m": "?"
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        launchSignpostID = OSSignpostID(log: Self.log)
        os_signpost(.begin, log: Self.log, name: "ColdLaunchToFirstKey", signpostID: launchSignpostID)
        loadAtomicSettingsSnapshot()
        buildKeyboardUI()
        NotificationCenter.default.addObserver(self, selector: #selector(handleHardwareKeyboardChange), name: .GCKeyboardDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleHardwareKeyboardChange), name: .GCKeyboardDidDisconnect, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleHardwareKeyboardChange() {
        let attached = (GCKeyboard.coalesced != nil)
        keyGridContainer.isHidden = attached || activePanel != .keyboard
        numberRowStack.isHidden = attached || !showNumberRow || activePanel != .keyboard
        updateRootHeight()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clipboardStore.pruneExpired()
        reloadSnapshotsIfChanged()
        updateGlobeButtonVisibility()
        applyTextInputTraits()
        updateStatusBanner()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.updateRootHeight(for: size)
        })
    }

    private func updateRootHeight(for size: CGSize? = nil) {
        let targetSize = size ?? view?.bounds.size ?? CGSize(width: 390, height: 844)
        let isLandscape = targetSize.width > 500
        let hardwareKeyboardAttached = (GCKeyboard.coalesced != nil)
        let extraEdit: CGFloat = isEditToolbarVisible ? 36 : 0
        let base: CGFloat
        if hardwareKeyboardAttached {
            base = 58
        } else if isLandscape {
            base = (showNumberRow ? 210 : 184) * min(heightScale, 1.05) + extraEdit
        } else {
            base = (showNumberRow ? 296 : 260) * heightScale + extraEdit
        }
        rootHeightConstraint?.constant = base
    }

    private func reloadSnapshotsIfChanged() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return
        }
        let snapshotsDir = container.appendingPathComponent("Snapshots", isDirectory: true)
        let settingsURL = snapshotsDir.appendingPathComponent("settings-snapshot.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: settingsURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           mtime != lastSettingsMtime {
            lastSettingsMtime = mtime
            loadAtomicSettingsSnapshot()
            if !useGlassBackdrop {
                view?.backgroundColor = theme.background
            }
            statusLabel.isHidden = !showTelemetryBar
            numberRowStack.isHidden = !showNumberRow || (GCKeyboard.coalesced != nil)
            swipeTrailView.trailStyle = trailStyle
            swipeTrailView.trailColor = trailColor
            swipeTrailView.trailWidth = trailWidth
            updateRootHeight()
            rebuildKeyRows()
            if let engine = engineBox?.pointer {
                _ = kf_engine_set_adaptive_learning(engine, adaptiveLearningEnabled)
                _ = kf_engine_set_contextual_grammar(engine, contextualGrammarEnabled)
                let lastAppliedReset = UserDefaults.standard.integer(forKey: "keyforge_last_reset_epoch")
                if pendingResetHabitsEpoch > lastAppliedReset {
                    _ = kf_engine_reset_learned_habits(engine)
                    UserDefaults.standard.set(pendingResetHabitsEpoch, forKey: "keyforge_last_reset_epoch")
                }
                loadAtomicSnippetsSnapshot(engine: engine)
                languagesCSV.withCString { _ = kf_engine_set_languages(engine, $0) }
            }
        }
        let customDictURL = snapshotsDir.appendingPathComponent("custom_merged.kfd1")
        if let engine = engineBox?.pointer,
           let attrs = try? FileManager.default.attributesOfItem(atPath: customDictURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           mtime != lastCustomDictMtime {
            lastCustomDictMtime = mtime
            var entryCount: UInt32 = 0
            customDictURL.path.withCString { cPath in
                _ = kf_engine_load_dict_mmap(engine, cPath, &entryCount)
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateGlobeButtonVisibility()
        applyTextInputTraits()

        if !didRecordFirstPaint {
            didRecordFirstPaint = true
            os_signpost(.end, log: Self.log, name: "ColdLaunchToFirstKey", signpostID: launchSignpostID)
            DispatchQueue.main.async { [weak self] in
                self?.initializeRustAndLexicon()
                self?.refreshSuggestions()
                self?.updateStatusBanner()
            }
        }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        applyTextInputTraits()
        refreshSuggestions()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        activeNetworkTask?.cancel()
        activeNetworkTask = nil
        backspaceRepeatTask?.cancel()
        backspaceRepeatTask = nil
        hapticGenerator = nil
        let gif = gifClient
        Task { await gif.purgeCaches() }
        if let engine = engineBox?.pointer {
            confirmPendingSwipeIfAny()
            _ = kf_engine_flush_habits(engine)
            _ = kf_engine_shrink_caches(engine)
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        activeNetworkTask?.cancel()
        activeNetworkTask = nil
        hapticGenerator = nil
        localUndoRing.removeAll(keepingCapacity: false)
        let gif = gifClient
        Task { await gif.purgeCaches() }
        if let engine = engineBox?.pointer {
            confirmPendingSwipeIfAny()
            _ = kf_engine_flush_habits(engine)
            _ = kf_engine_shrink_caches(engine)
        }
    }

    // MARK: - Deferred Initialization

    private func initializeRustAndLexicon() {
        if engineBox == nil {
            engineBox = EngineBox()
        }
        if let engine = engineBox?.pointer {
            var loadedCustom = false
            if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
                let customPath = container.appendingPathComponent("Snapshots/custom_merged.kfd1").path
                if FileManager.default.fileExists(atPath: customPath) {
                    var entryCount: UInt32 = 0
                    let rc = customPath.withCString { cPath in
                        kf_engine_load_dict_mmap(engine, cPath, &entryCount)
                    }
                    loadedCustom = (rc == KF_OK)
                }
            }
            if !loadedCustom, let dictPath = Bundle.main.path(forResource: "en_core", ofType: "kfd1") {
                var entryCount: UInt32 = 0
                dictPath.withCString { cPath in
                    _ = kf_engine_load_dict_mmap(engine, cPath, &entryCount)
                }
            }
            let dbPath = extensionPrivatePersonalDictPath()
            dbPath.withCString { cPath in
                _ = kf_engine_open_personal_dict(engine, cPath)
            }
            _ = kf_engine_set_adaptive_learning(engine, adaptiveLearningEnabled)
            _ = kf_engine_set_contextual_grammar(engine, contextualGrammarEnabled)
            let lastAppliedReset = UserDefaults.standard.integer(forKey: "keyforge_last_reset_epoch")
            if pendingResetHabitsEpoch > lastAppliedReset {
                _ = kf_engine_reset_learned_habits(engine)
                UserDefaults.standard.set(pendingResetHabitsEpoch, forKey: "keyforge_last_reset_epoch")
            }
            loadAtomicSnippetsSnapshot(engine: engine)
            languagesCSV.withCString { cStr in
                _ = kf_engine_set_languages(engine, cStr)
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lexicon = await self.requestSupplementaryLexicon()
            guard let engine = self.engineBox?.pointer else { return }
            for entry in lexicon.entries {
                entry.documentText.withCString { cStr in
                    _ = kf_engine_register_lexicon_word(engine, cStr)
                }
            }
        }
    }

    private func extensionPrivatePersonalDictPath() -> String {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("user_dict.sqlite").path
    }

    private func loadAtomicSettingsSnapshot() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return
        }
        let snapshotURL = container
            .appendingPathComponent("Snapshots", isDirectory: true)
            .appendingPathComponent("settings-snapshot.json")
        guard let data = try? Data(contentsOf: snapshotURL),
              let parsed = try? JSONDecoder().decode(LocalSettings.self, from: data) else {
            return
        }
        if let numRow = parsed.show_number_row {
            showNumberRow = numRow
        }
        if let scale = parsed.height_scale {
            heightScale = CGFloat(min(max(scale, 0.85), 1.25))
        }
        if let themeID = parsed.theme_id {
            theme = KeyboardTheme.resolve(
                themeID,
                customBgHex: parsed.custom_bg_hex,
                customKeyHex: parsed.custom_key_hex,
                customSpecialHex: parsed.custom_special_hex,
                customTextHex: parsed.custom_text_hex,
                customAccentHex: parsed.custom_accent_hex
            )
        }
        if let glass = parsed.use_glass_backdrop { useGlassBackdrop = glass }
        if let cr = parsed.key_corner_radius { keyCornerRadius = CGFloat(min(max(cr, 0), 14)) }
        if let sp = parsed.key_spacing { keySpacing = CGFloat(min(max(sp, 2), 8)) }
        if let borders = parsed.show_key_borders { showKeyBorders = borders }
        if let ks = parsed.keycap_style { keycapStyle = ks }
        if let tb = parsed.show_telemetry_bar { showTelemetryBar = tb }
        if let te = parsed.trail_enabled { trailEnabled = te }
        if let ts = parsed.trail_style { trailStyle = ts }
        if let tc = parsed.trail_color_hex { trailColor = KeyboardTheme.color(fromHex: tc, fallback: theme.accentBackground) }
        if let tw = parsed.trail_width { trailWidth = CGFloat(min(max(tw, 3), 12)) }
        if let fd = parsed.flick_direction { flickDirection = fd }
        if let sub = parsed.show_sub_labels { showSubLabels = sub }
        if let pop = parsed.show_key_popups { showKeyPopups = pop }
        if let syms = parsed.period_popup_symbols, !syms.isEmpty { periodPopupSymbols = syms }
        if let adaptive = parsed.adaptive_learning_enabled { adaptiveLearningEnabled = adaptive }
        if let grammar = parsed.contextual_grammar_enabled { contextualGrammarEnabled = grammar }
        if let cc = parsed.clipboard_capture_enabled { clipboardCaptureEnabled = cc }
        if let resetEpoch = parsed.reset_habits_epoch { pendingResetHabitsEpoch = resetEpoch }
        if let haptics = parsed.haptic_strength {
            hapticStrength = haptics
        }
        if let oneHand = parsed.one_handed_mode {
            oneHandedMode = oneHand
        }
        if let langs = parsed.languages_csv, !langs.isEmpty {
            languagesCSV = langs
        }
        let agentURL = container
            .appendingPathComponent("Snapshots", isDirectory: true)
            .appendingPathComponent("agent-snapshot.json")
        if let agentData = try? Data(contentsOf: agentURL),
           let parsedAgent = try? JSONDecoder().decode(AgentConfig.self, from: agentData) {
            agentConfig = parsedAgent
        }
    }

    private func loadAtomicSnippetsSnapshot(engine: OpaquePointer) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return
        }
        let snippetsURL = container
            .appendingPathComponent("Snapshots", isDirectory: true)
            .appendingPathComponent("snippets-snapshot.json")
        guard let jsonText = try? String(contentsOf: snippetsURL, encoding: .utf8) else { return }
        jsonText.withCString { cStr in
            _ = kf_engine_load_snippets_json(engine, cStr)
        }
    }

    // MARK: - UI Construction

    private func buildKeyboardUI() {
        guard let rootView = view else { return }
        if useGlassBackdrop {
            rootView.backgroundColor = .clear
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            blur.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(blur)
            NSLayoutConstraint.activate([
                blur.topAnchor.constraint(equalTo: rootView.topAnchor),
                blur.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
                blur.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
                blur.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
            ])
        } else {
            rootView.backgroundColor = theme.background
        }

        let hardwareKeyboardAttached = (GCKeyboard.coalesced != nil)
        let baseHeight: CGFloat = hardwareKeyboardAttached ? 58 : (showNumberRow ? 296 : 260) * heightScale
        let hc = rootView.heightAnchor.constraint(equalToConstant: baseHeight)
        hc.priority = UILayoutPriority(999)
        hc.isActive = true
        rootHeightConstraint = hc

        statusLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        statusLabel.textColor = theme.secondaryText
        statusLabel.textAlignment = .center
        statusLabel.isHidden = !showTelemetryBar
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        // Suggestion bar + quick SF Symbol utility triggers
        suggestionBar.axis = .horizontal
        suggestionBar.spacing = 4
        suggestionBar.distribution = .fillEqually
        suggestionBar.translatesAutoresizingMaskIntoConstraints = false

        suggestionButtons = (0..<3).map { idx in
            let btn = UIButton(type: .system)
            btn.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
            btn.setTitleColor(theme.keyText, for: .normal)
            btn.backgroundColor = theme.specialKeyBackground.withAlphaComponent(0.7)
            btn.layer.cornerRadius = 8
            btn.layer.borderWidth = 0.5
            btn.layer.borderColor = theme.secondaryText.withAlphaComponent(0.18).cgColor
            btn.accessibilityTraits = .keyboardKey
            btn.tag = idx
            btn.addAction(UIAction { [weak self] _ in
                self?.handleSuggestionTap(index: idx)
            }, for: .touchUpInside)
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleSuggestionLongPress(_:)))
            longPress.minimumPressDuration = 0.45
            btn.addGestureRecognizer(longPress)
            return btn
        }
        for btn in suggestionButtons {
            suggestionBar.addArrangedSubview(btn)
        }

        let emojiToggle = makeToolbarSymbolButton(symbolName: "face.smiling", accessibilityLabel: "Emoji Picker") { [weak self] in
            self?.togglePanel(.emoji)
        }
        let searchToggle = makeToolbarSymbolButton(symbolName: "magnifyingglass", accessibilityLabel: "Reference Search") { [weak self] in
            self?.togglePanel(.search)
        }
        let gifToggle = makeToolbarSymbolButton(symbolName: "photo.on.rectangle.angled", accessibilityLabel: "GIF Search") { [weak self] in
            self?.togglePanel(.gif)
        }
        let clipToggle = makeToolbarSymbolButton(symbolName: "doc.on.clipboard", accessibilityLabel: "Clipboard History") { [weak self] in
            self?.togglePanel(.clipboard)
        }

        devModeButton.setImage(UIImage(systemName: "terminal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        devModeButton.tintColor = theme.keyText
        devModeButton.backgroundColor = theme.specialKeyBackground.withAlphaComponent(0.75)
        devModeButton.layer.cornerRadius = 8
        devModeButton.accessibilityLabel = "Developer Layer and Raw Code Mode"
        devModeButton.accessibilityTraits = .keyboardKey
        devModeButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        devModeButton.addAction(UIAction { [weak self] _ in
            self?.toggleDevCodeMode()
        }, for: .touchUpInside)

        let editToggle = makeToolbarSymbolButton(symbolName: "slider.horizontal.3", accessibilityLabel: "Toggle Editing Toolbar") { [weak self] in
            guard let self else { return }
            self.isEditToolbarVisible.toggle()
            self.editToolbar.isHidden = !self.isEditToolbarVisible
            self.updateRootHeight()
        }

        var toolButtons: [UIView] = [emojiToggle, searchToggle, gifToggle, clipToggle]
        if agentConfig.enabled {
            let aiToggle = makeToolbarSymbolButton(symbolName: "sparkles", accessibilityLabel: "Optional AI Assistant") { [weak self] in
                self?.togglePanel(.ai)
            }
            toolButtons.append(aiToggle)
        }
        toolButtons.append(contentsOf: [devModeButton, editToggle])

        let toolsScroll = UIScrollView()
        toolsScroll.showsHorizontalScrollIndicator = false
        toolsScroll.translatesAutoresizingMaskIntoConstraints = false
        let toolsStack = UIStackView(arrangedSubviews: toolButtons)
        toolsStack.axis = .horizontal
        toolsStack.spacing = 4
        toolsStack.translatesAutoresizingMaskIntoConstraints = false
        toolsScroll.addSubview(toolsStack)
        NSLayoutConstraint.activate([
            toolsStack.topAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.topAnchor),
            toolsStack.bottomAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.bottomAnchor),
            toolsStack.leadingAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.leadingAnchor),
            toolsStack.trailingAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.trailingAnchor),
            toolsStack.heightAnchor.constraint(equalTo: toolsScroll.frameLayoutGuide.heightAnchor),
            toolsScroll.widthAnchor.constraint(equalToConstant: 136)
        ])

        let topBar = UIStackView(arrangedSubviews: [suggestionBar, toolsScroll])
        topBar.axis = .horizontal
        topBar.spacing = 4
        topBar.translatesAutoresizingMaskIntoConstraints = false

        // Scoped Editing Toolbar
        editToolbar.axis = .horizontal
        editToolbar.spacing = 4
        editToolbar.distribution = .fillEqually
        editToolbar.isHidden = true
        editToolbar.translatesAutoresizingMaskIntoConstraints = false
        buildEditToolbar()

        // Optional Persistent Number Row
        numberRowStack.axis = .horizontal
        numberRowStack.spacing = 4
        numberRowStack.distribution = .fillEqually
        numberRowStack.isHidden = !showNumberRow
        numberRowStack.translatesAutoresizingMaskIntoConstraints = false
        for digit in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"] {
            let btn = makeKeyButton(title: digit, showPop: true)
            btn.addAction(UIAction { [weak self] _ in
                self?.triggerKeyHaptic()
                self?.insertDirectText(digit)
            }, for: .touchUpInside)
            numberRowStack.addArrangedSubview(btn)
        }

        // Main Key Grid with Swipe Pan Recognizer & Trail Overlay
        keyGridContainer.translatesAutoresizingMaskIntoConstraints = false
        keyGridStack.axis = .vertical
        keyGridStack.spacing = keySpacing + 2
        keyGridStack.distribution = .fillEqually
        keyGridStack.translatesAutoresizingMaskIntoConstraints = false
        keyGridContainer.addSubview(keyGridStack)

        swipeTrailView.trailStyle = trailStyle
        swipeTrailView.trailColor = trailColor
        swipeTrailView.trailWidth = trailWidth
        swipeTrailView.translatesAutoresizingMaskIntoConstraints = false
        keyGridContainer.addSubview(swipeTrailView)

        let swipePan = UIPanGestureRecognizer(target: self, action: #selector(handleKeyGridSwipe(_:)))
        swipePan.cancelsTouchesInView = true
        swipePan.delaysTouchesBegan = false
        swipePan.delegate = self
        keyGridContainer.addGestureRecognizer(swipePan)

        NSLayoutConstraint.activate([
            keyGridStack.topAnchor.constraint(equalTo: keyGridContainer.topAnchor),
            keyGridStack.leadingAnchor.constraint(equalTo: keyGridContainer.leadingAnchor),
            keyGridStack.trailingAnchor.constraint(equalTo: keyGridContainer.trailingAnchor),
            keyGridStack.bottomAnchor.constraint(equalTo: keyGridContainer.bottomAnchor),

            swipeTrailView.topAnchor.constraint(equalTo: keyGridContainer.topAnchor),
            swipeTrailView.leadingAnchor.constraint(equalTo: keyGridContainer.leadingAnchor),
            swipeTrailView.trailingAnchor.constraint(equalTo: keyGridContainer.trailingAnchor),
            swipeTrailView.bottomAnchor.constraint(equalTo: keyGridContainer.bottomAnchor)
        ])

        // Utility Panel (Emoji Picker / Explicit Clipboard History)
        utilityPanelStack.axis = .vertical
        utilityPanelStack.spacing = 6
        utilityPanelStack.isHidden = true
        utilityPanelStack.translatesAutoresizingMaskIntoConstraints = false

        rebuildKeyRows()

        let mainStack = UIStackView(arrangedSubviews: [
            statusLabel, topBar, editToolbar, numberRowStack, keyGridContainer, utilityPanelStack
        ])
        mainStack.axis = .vertical
        mainStack.spacing = 4
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(mainStack)

        let leftInset: CGFloat = (oneHandedMode == "right") ? 56 : 6
        let rightInset: CGFloat = (oneHandedMode == "left") ? -56 : -6

        NSLayoutConstraint.activate([
            statusLabel.heightAnchor.constraint(equalToConstant: 14),
            topBar.heightAnchor.constraint(equalToConstant: 34),
            editToolbar.heightAnchor.constraint(equalToConstant: 32),
            numberRowStack.heightAnchor.constraint(equalToConstant: 34),

            mainStack.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 4),
            mainStack.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: leftInset),
            mainStack.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: rightInset),
            mainStack.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -6)
        ])
        if hardwareKeyboardAttached {
            keyGridContainer.isHidden = true
            numberRowStack.isHidden = true
        }
    }

    private func makeToolbarSymbolButton(symbolName: String, accessibilityLabel: String, action: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        btn.setImage(UIImage(systemName: symbolName, withConfiguration: cfg), for: .normal)
        btn.tintColor = theme.keyText
        btn.backgroundColor = theme.specialKeyBackground.withAlphaComponent(0.75)
        btn.layer.cornerRadius = 8
        btn.accessibilityLabel = accessibilityLabel
        btn.accessibilityTraits = .keyboardKey
        btn.widthAnchor.constraint(equalToConstant: 30).isActive = true
        btn.addAction(UIAction { [weak self] _ in
            self?.triggerKeyHaptic()
            action()
        }, for: .touchUpInside)
        return btn
    }

    private func buildEditToolbar() {
        let items: [(String, String, () -> Void)] = [
            ("←", "Move Cursor Left", { [weak self] in self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: -1) }),
            ("→", "Move Cursor Right", { [weak self] in self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: 1) }),
            ("⇤", "Word Left", { [weak self] in self?.moveCursorByWord(left: true) }),
            ("⇥", "Word Right", { [weak self] in self?.moveCursorByWord(left: false) }),
            ("Del→", "Forward Delete", { [weak self] in self?.performGraphemeSafeForwardDelete() }),
            ("Undo", "Local Undo", { [weak self] in self?.performLocalUndo() })
        ]
        for (title, label, action) in items {
            let btn = makeKeyButton(title: title, fontSize: 13)
            btn.accessibilityLabel = label
            btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
            editToolbar.addArrangedSubview(btn)
        }
    }

    // MARK: - Panels (Emoji & Explicit Clipboard History)

    private func togglePanel(_ target: ActivePanel) {
        activeNetworkTask?.cancel()
        activePanel = (activePanel == target) ? .keyboard : target
        let showingKeys = (activePanel == .keyboard)
        keyGridContainer.isHidden = !showingKeys
        numberRowStack.isHidden = !showingKeys || !showNumberRow
        utilityPanelStack.isHidden = showingKeys

        switch activePanel {
        case .keyboard:
            break
        case .emoji:
            renderEmojiPanel(query: extractCurrentWord(from: textDocumentProxy.documentContextBeforeInput ?? ""))
        case .clipboard:
            clipboardStore.pruneExpired()
            renderClipboardPanel()
        case .search:
            renderReferenceSearchPanel(query: extractCurrentWord(from: textDocumentProxy.documentContextBeforeInput ?? ""))
        case .gif:
            renderGifPanel(query: extractCurrentWord(from: textDocumentProxy.documentContextBeforeInput ?? ""))
        case .ai:
            renderAIPanel()
        }
    }

    private func renderAIPanel() {
        clearStack(utilityPanelStack)
        guard hasFullAccess else {
            let notice = UILabel()
            notice.text = "Enable Allow Full Access in iOS Settings for optional BYOK AI."
            notice.font = .systemFont(ofSize: 12)
            notice.textColor = theme.secondaryText
            notice.numberOfLines = 2
            utilityPanelStack.addArrangedSubview(notice)
            return
        }
        guard agentConfig.enabled && agentConfig.consentAccepted else {
            let notice = UILabel()
            notice.text = "AI is off by default. Enable it and accept provider consent in KeyForge Settings."
            notice.font = .systemFont(ofSize: 12)
            notice.textColor = theme.secondaryText
            notice.numberOfLines = 2
            utilityPanelStack.addArrangedSubview(notice)
            return
        }

        let contextText = textDocumentProxy.selectedText
            ?? textDocumentProxy.documentContextBeforeInput
            ?? ""
        let trimmed = contextText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSensitive = AgentClient.containsSensitivePattern(trimmed)

        let preview = UILabel()
        let snippet = trimmed.isEmpty ? "(no text in field)" : String(trimmed.prefix(56))
        preview.text = hasSensitive
            ? "⚠️ Possible secret/OTP detected! Preview: \"\(snippet)\""
            : "Payload preview (\(agentConfig.provider)): \"\(snippet)\""
        preview.font = .systemFont(ofSize: 11, weight: .medium)
        preview.textColor = hasSensitive ? .systemRed : theme.secondaryText
        preview.numberOfLines = 2
        utilityPanelStack.addArrangedSubview(preview)

        let actionsRow = UIStackView()
        actionsRow.axis = .horizontal
        actionsRow.spacing = 4
        actionsRow.distribution = .fillEqually

        let actions: [(String, String, Bool)] = [
            ("Rewrite", "Rewrite clearly and concisely.", false),
            ("Shorten", "Shorten this text while keeping the exact meaning.", false),
            ("Reply", "Draft a concise, polite reply to this message.", true),
            ("Table", "Convert this text into a clean Markdown table.", true)
        ]
        for (label, instruction, deep) in actions {
            let btn = makeKeyButton(title: label, fontSize: 12)
            btn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if hasSensitive {
                    self.presentInlineActionSheet(title: "Possible secret/OTP detected. Send to \(self.agentConfig.provider)?", actions: [
                        ("Send Anyway", true, { [weak self] in
                            self?.confirmAndDispatchAI(label: label, instruction: instruction, payload: trimmed, useDeep: deep)
                        })
                    ])
                } else {
                    self.confirmAndDispatchAI(label: label, instruction: instruction, payload: trimmed, useDeep: deep)
                }
            }, for: .touchUpInside)
            actionsRow.addArrangedSubview(btn)
        }
        utilityPanelStack.addArrangedSubview(actionsRow)

        if !agentConfig.webhookURL.isEmpty && trimmed.hasPrefix("/") {
            let parts = trimmed.split(separator: " ", maxSplits: 1)
            let cmd = String(parts.first ?? "/ask")
            let arg = parts.count > 1 ? String(parts[1]) : ""
            let hookBtn = makeKeyButton(title: "Run Slash Webhook (\(cmd))", fontSize: 12, fill: theme.accentBackground, textColor: theme.accentText)
            hookBtn.addAction(UIAction { [weak self] _ in
                self?.dispatchSlashWebhook(command: cmd, argument: arg, originalContext: contextText)
            }, for: .touchUpInside)
            utilityPanelStack.addArrangedSubview(hookBtn)
        }
    }

    private func confirmAndDispatchAI(label: String, instruction: String, payload: String, useDeep: Bool) {
        guard !payload.isEmpty else { return }
        let apiKey = KeyForgeKeychain.load(account: "ai_api_key") ?? ""
        let originalContext = textDocumentProxy.documentContextBeforeInput ?? ""
        networkRevision += 1
        let rev = networkRevision
        let cfg = agentConfig
        let client = agentClient

        clearStack(utilityPanelStack)
        let busy = UILabel()
        busy.text = "Running \(label) via \(cfg.provider)..."
        busy.font = .systemFont(ofSize: 12)
        busy.textColor = theme.secondaryText
        utilityPanelStack.addArrangedSubview(busy)

        activeNetworkTask = Task { @MainActor [weak self] in
            do {
                let output = try await client.runTransform(
                    instruction: instruction,
                    contextText: payload,
                    useDeepModel: useDeep,
                    config: cfg,
                    apiKey: apiKey
                )
                guard let self, self.networkRevision == rev else { return }
                let currentContext = self.textDocumentProxy.documentContextBeforeInput ?? ""
                guard currentContext == originalContext else {
                    busy.text = "Cancelled stale AI result (field changed)."
                    return
                }
                if let sel = self.textDocumentProxy.selectedText, !sel.isEmpty {
                    self.textDocumentProxy.deleteBackward()
                } else if originalContext.hasSuffix(payload) {
                    for _ in payload {
                        self.textDocumentProxy.deleteBackward()
                    }
                }
                self.textDocumentProxy.insertText(output)
                self.togglePanel(.keyboard)
            } catch {
                guard let self, self.networkRevision == rev else { return }
                busy.text = error.localizedDescription
            }
        }
    }

    private func dispatchSlashWebhook(command: String, argument: String, originalContext: String) {
        let token = KeyForgeKeychain.load(account: "ai_webhook_token") ?? ""
        networkRevision += 1
        let rev = networkRevision
        let cfg = agentConfig
        let client = agentClient

        clearStack(utilityPanelStack)
        let busy = UILabel()
        busy.text = "Calling HTTPS webhook for \(command)..."
        busy.font = .systemFont(ofSize: 12)
        busy.textColor = theme.secondaryText
        utilityPanelStack.addArrangedSubview(busy)

        activeNetworkTask = Task { @MainActor [weak self] in
            do {
                let result = try await client.runSlashWebhook(command: command, argument: argument, config: cfg, token: token)
                guard let self, self.networkRevision == rev else { return }
                guard (self.textDocumentProxy.documentContextBeforeInput ?? "") == originalContext else {
                    busy.text = "Cancelled stale webhook result (field changed)."
                    return
                }
                self.textDocumentProxy.insertText("\n" + result)
                self.togglePanel(.keyboard)
            } catch {
                guard let self, self.networkRevision == rev else { return }
                busy.text = error.localizedDescription
            }
        }
    }

    private func makeDrawerHeader(title: String) -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .center

        let pill = UILabel()
        pill.text = "  " + title + "  "
        pill.font = .systemFont(ofSize: 12, weight: .semibold)
        pill.textColor = theme.keyText
        pill.backgroundColor = theme.specialKeyBackground.withAlphaComponent(0.85)
        pill.layer.cornerRadius = 8
        pill.clipsToBounds = true
        pill.heightAnchor.constraint(equalToConstant: 26).isActive = true
        row.addArrangedSubview(pill)

        let closeBtn = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: cfg), for: .normal)
        closeBtn.tintColor = theme.secondaryText
        closeBtn.accessibilityLabel = "Back to Keyboard"
        closeBtn.widthAnchor.constraint(equalToConstant: 28).isActive = true
        closeBtn.addAction(UIAction { [weak self] _ in
            self?.triggerKeyHaptic()
            self?.togglePanel(.keyboard)
        }, for: .touchUpInside)
        row.addArrangedSubview(closeBtn)
        return row
    }

    private func makeEmptyStateCard(symbol: String, title: String, subtitle: String) -> UIView {
        let card = UIView()
        card.backgroundColor = theme.keyBackground
        card.layer.cornerRadius = 12
        card.layer.borderWidth = 0.5
        card.layer.borderColor = theme.secondaryText.withAlphaComponent(0.22).cgColor

        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)))
        icon.tintColor = theme.accentBackground
        icon.contentMode = .scaleAspectFit

        let tLbl = UILabel()
        tLbl.text = title
        tLbl.font = .systemFont(ofSize: 14, weight: .semibold)
        tLbl.textColor = theme.keyText
        tLbl.textAlignment = .center

        let sLbl = UILabel()
        sLbl.text = subtitle
        sLbl.font = .systemFont(ofSize: 12)
        sLbl.textColor = theme.secondaryText
        sLbl.textAlignment = .center
        sLbl.numberOfLines = 3

        let stack = UIStackView(arrangedSubviews: [icon, tLbl, sLbl])
        stack.axis = .vertical
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])
        return card
    }

    private func renderReferenceSearchPanel(query: String) {
        clearStack(utilityPanelStack)
        let searchQuery = query.isEmpty ? "Swift" : query
        utilityPanelStack.addArrangedSubview(makeDrawerHeader(title: "Search: \(searchQuery)"))

        let quickRow = UIStackView()
        quickRow.axis = .horizontal
        quickRow.spacing = 6
        quickRow.distribution = .fillEqually
        let quickTerms: [(String, String)] = [
            ("Clipboard", (hasFullAccess ? UIPasteboard.general.string : nil)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32).description ?? ""),
            ("iOS", "iOS"),
            ("Rust", "Rust (programming language)"),
            ("AI", "Artificial intelligence")
        ]
        for (lbl, term) in quickTerms where !term.isEmpty {
            let qBtn = makeKeyButton(title: lbl, fontSize: 11, fill: theme.specialKeyBackground, textColor: theme.keyText)
            qBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
            qBtn.addAction(UIAction { [weak self] _ in
                self?.triggerKeyHaptic()
                self?.renderReferenceSearchPanel(query: term)
            }, for: .touchUpInside)
            quickRow.addArrangedSubview(qBtn)
        }
        if !quickRow.arrangedSubviews.isEmpty {
            utilityPanelStack.addArrangedSubview(quickRow)
        }

        guard hasFullAccess else {
            utilityPanelStack.addArrangedSubview(makeEmptyStateCard(
                symbol: "magnifyingglass.circle",
                title: "Full Access Needed",
                subtitle: "Enable Allow Full Access in iOS Settings to search Wikipedia reference cards."
            ))
            return
        }

        let loading = UILabel()
        loading.text = "Fetching Wikipedia cards for \"\(searchQuery)\"..."
        loading.font = .systemFont(ofSize: 12)
        loading.textColor = theme.secondaryText
        loading.textAlignment = .center
        utilityPanelStack.addArrangedSubview(loading)

        networkRevision += 1
        let rev = networkRevision
        let client = referenceSearch
        activeNetworkTask = Task { @MainActor [weak self] in
            let cards = await client.search(query: searchQuery)
            guard let self, self.networkRevision == rev, self.activePanel == .search else { return }
            self.clearStack(self.utilityPanelStack)
            self.utilityPanelStack.addArrangedSubview(self.makeDrawerHeader(title: "Search: \(searchQuery)"))

            if cards.isEmpty {
                self.utilityPanelStack.addArrangedSubview(self.makeEmptyStateCard(
                    symbol: "doc.text.magnifyingglass",
                    title: "No Results",
                    subtitle: "No Wikipedia reference cards matched \"\(searchQuery)\"."
                ))
                return
            }

            let scroll = UIScrollView()
            scroll.showsVerticalScrollIndicator = true
            let listStack = UIStackView()
            listStack.axis = .vertical
            listStack.spacing = 8
            listStack.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(listStack)
            NSLayoutConstraint.activate([
                listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
            ])

            for card in cards {
                let cardView = UIView()
                cardView.backgroundColor = self.theme.keyBackground
                cardView.layer.cornerRadius = 10
                cardView.layer.borderWidth = 0.5
                cardView.layer.borderColor = self.theme.secondaryText.withAlphaComponent(0.22).cgColor

                let titleLbl = UILabel()
                titleLbl.text = card.title
                titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)
                titleLbl.textColor = self.theme.keyText

                let descLbl = UILabel()
                descLbl.text = card.summary
                descLbl.font = .systemFont(ofSize: 11.5)
                descLbl.textColor = self.theme.secondaryText
                descLbl.numberOfLines = 2

                var summaryCfg = UIButton.Configuration.filled()
                summaryCfg.title = "Insert Summary"
                summaryCfg.baseBackgroundColor = self.theme.accentBackground
                summaryCfg.baseForegroundColor = self.theme.accentText
                summaryCfg.cornerStyle = .medium
                summaryCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
                summaryCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = .systemFont(ofSize: 11, weight: .semibold)
                    return out
                }
                let summaryPill = UIButton(configuration: summaryCfg)
                summaryPill.addAction(UIAction { [weak self] _ in
                    self?.triggerKeyHaptic()
                    self?.insertDirectText("\(card.title): \(card.summary) ")
                }, for: .touchUpInside)

                var linkCfg = UIButton.Configuration.filled()
                linkCfg.title = "Insert Link"
                linkCfg.baseBackgroundColor = self.theme.specialKeyBackground
                linkCfg.baseForegroundColor = self.theme.keyText
                linkCfg.cornerStyle = .medium
                linkCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
                linkCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = .systemFont(ofSize: 11, weight: .medium)
                    return out
                }
                let linkPill = UIButton(configuration: linkCfg)
                linkPill.addAction(UIAction { [weak self] _ in
                    self?.triggerKeyHaptic()
                    self?.insertDirectText("\(card.urlString) ")
                }, for: .touchUpInside)

                let actionRow = UIStackView(arrangedSubviews: [summaryPill, linkPill, UIView()])
                actionRow.axis = .horizontal
                actionRow.spacing = 6

                let inner = UIStackView(arrangedSubviews: [titleLbl, descLbl, actionRow])
                inner.axis = .vertical
                inner.spacing = 4
                inner.translatesAutoresizingMaskIntoConstraints = false
                cardView.addSubview(inner)
                NSLayoutConstraint.activate([
                    inner.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 8),
                    inner.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -8),
                    inner.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
                    inner.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10)
                ])
                listStack.addArrangedSubview(cardView)
            }
            self.utilityPanelStack.addArrangedSubview(scroll)
        }
    }

    private func renderGifPanel(query: String) {
        clearStack(utilityPanelStack)
        let searchQuery = query.isEmpty ? "trending" : query
        utilityPanelStack.addArrangedSubview(makeDrawerHeader(title: "GIFs: \(searchQuery)"))

        guard hasFullAccess else {
            utilityPanelStack.addArrangedSubview(makeEmptyStateCard(
                symbol: "photo.on.rectangle.angled",
                title: "Full Access Needed",
                subtitle: "Enable Allow Full Access in iOS Settings to browse and copy GIFs."
            ))
            return
        }
        guard let apiKey = KeyForgeKeychain.load(account: "giphy_api_key"), !apiKey.isEmpty else {
            utilityPanelStack.addArrangedSubview(makeEmptyStateCard(
                symbol: "key.fill",
                title: "Add Optional GIF Key",
                subtitle: "Open KeyForge Settings > Media to paste a free Giphy API key into your iOS Keychain."
            ))
            return
        }

        // Category quick-filter pills
        let catsScroll = UIScrollView()
        catsScroll.showsHorizontalScrollIndicator = false
        catsScroll.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let catsStack = UIStackView()
        catsStack.axis = .horizontal
        catsStack.spacing = 6
        catsStack.translatesAutoresizingMaskIntoConstraints = false
        catsScroll.addSubview(catsStack)
        NSLayoutConstraint.activate([
            catsStack.topAnchor.constraint(equalTo: catsScroll.contentLayoutGuide.topAnchor),
            catsStack.bottomAnchor.constraint(equalTo: catsScroll.contentLayoutGuide.bottomAnchor),
            catsStack.leadingAnchor.constraint(equalTo: catsScroll.contentLayoutGuide.leadingAnchor),
            catsStack.trailingAnchor.constraint(equalTo: catsScroll.contentLayoutGuide.trailingAnchor),
            catsStack.heightAnchor.constraint(equalTo: catsScroll.frameLayoutGuide.heightAnchor)
        ])
        for cat in ["Trending", "Reactions", "Thumbs Up", "Celebrate", "Coding"] {
            let selected = cat.lowercased() == searchQuery.lowercased()
            var catCfg = UIButton.Configuration.filled()
            catCfg.title = cat
            catCfg.baseBackgroundColor = selected ? theme.accentBackground : theme.specialKeyBackground
            catCfg.baseForegroundColor = selected ? theme.accentText : theme.keyText
            catCfg.cornerStyle = .capsule
            catCfg.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10)
            catCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 11.5, weight: .medium)
                return out
            }
            let pill = UIButton(configuration: catCfg)
            pill.addAction(UIAction { [weak self] _ in
                self?.triggerKeyHaptic()
                self?.renderGifPanel(query: cat)
            }, for: .touchUpInside)
            catsStack.addArrangedSubview(pill)
        }
        utilityPanelStack.addArrangedSubview(catsScroll)

        let toastPill = UILabel()
        toastPill.text = "Tap any GIF card to copy, then paste."
        toastPill.font = .systemFont(ofSize: 11, weight: .medium)
        toastPill.textColor = theme.secondaryText
        toastPill.textAlignment = .center
        utilityPanelStack.addArrangedSubview(toastPill)

        networkRevision += 1
        let rev = networkRevision
        let client = gifClient
        activeNetworkTask = Task { @MainActor [weak self] in
            let (items, errorMsg) = await client.searchWithStatus(query: searchQuery, apiKey: apiKey)
            guard let self, self.networkRevision == rev, self.activePanel == .gif else { return }
            if let errorMsg {
                toastPill.text = errorMsg
                toastPill.textColor = .systemRed
                return
            }
            if items.isEmpty {
                toastPill.text = "No GIF results for \"\(searchQuery)\"."
                return
            }

            let hScroll = UIScrollView()
            hScroll.showsHorizontalScrollIndicator = false
            let colsStack = UIStackView()
            colsStack.axis = .horizontal
            colsStack.spacing = 6
            colsStack.translatesAutoresizingMaskIntoConstraints = false
            hScroll.addSubview(colsStack)
            NSLayoutConstraint.activate([
                colsStack.topAnchor.constraint(equalTo: hScroll.contentLayoutGuide.topAnchor),
                colsStack.bottomAnchor.constraint(equalTo: hScroll.contentLayoutGuide.bottomAnchor),
                colsStack.leadingAnchor.constraint(equalTo: hScroll.contentLayoutGuide.leadingAnchor),
                colsStack.trailingAnchor.constraint(equalTo: hScroll.contentLayoutGuide.trailingAnchor),
                colsStack.heightAnchor.constraint(equalTo: hScroll.frameLayoutGuide.heightAnchor)
            ])

            // 2-row horizontal card carousel
            for colIdx in stride(from: 0, to: items.count, by: 2) {
                let col = UIStackView()
                col.axis = .vertical
                col.spacing = 6
                col.distribution = .fillEqually
                col.widthAnchor.constraint(equalToConstant: 112).isActive = true

                for item in items[colIdx..<min(colIdx + 2, items.count)] {
                    let cardBtn = UIButton(type: .custom)
                    cardBtn.backgroundColor = self.theme.specialKeyBackground
                    cardBtn.layer.cornerRadius = 10
                    cardBtn.clipsToBounds = true
                    cardBtn.setTitle(String(item.title.prefix(12)), for: .normal)
                    cardBtn.titleLabel?.font = .systemFont(ofSize: 10, weight: .medium)
                    cardBtn.setTitleColor(self.theme.secondaryText, for: .normal)

                    let thumbView = UIImageView()
                    thumbView.contentMode = .scaleAspectFill
                    thumbView.clipsToBounds = true
                    thumbView.isUserInteractionEnabled = false
                    thumbView.translatesAutoresizingMaskIntoConstraints = false
                    cardBtn.addSubview(thumbView)
                    NSLayoutConstraint.activate([
                        thumbView.topAnchor.constraint(equalTo: cardBtn.topAnchor),
                        thumbView.bottomAnchor.constraint(equalTo: cardBtn.bottomAnchor),
                        thumbView.leadingAnchor.constraint(equalTo: cardBtn.leadingAnchor),
                        thumbView.trailingAnchor.constraint(equalTo: cardBtn.trailingAnchor)
                    ])

                    cardBtn.addAction(UIAction { [weak self] _ in
                        guard self != nil else { return }
                        self?.triggerKeyHaptic(strong: true)
                        Task { @MainActor in
                            if let gifData = await client.fetchRawGifData(for: item) {
                                UIPasteboard.general.setData(gifData, forPasteboardType: UTType.gif.identifier)
                                toastPill.text = "✓ Copied GIF! Tap text field and choose Paste."
                                toastPill.textColor = self?.theme.accentBackground ?? .systemGreen
                            } else {
                                toastPill.text = "Could not download GIF (over 4 MB or network error)."
                                toastPill.textColor = .systemRed
                            }
                        }
                    }, for: .touchUpInside)
                    Task { @MainActor [weak self] in
                        if let thumb = await client.loadDownsampledThumbnail(for: item) {
                            guard let self, self.networkRevision == rev else { return }
                            thumbView.image = thumb
                            cardBtn.setTitle("", for: .normal)
                        }
                    }
                    col.addArrangedSubview(cardBtn)
                }
                colsStack.addArrangedSubview(col)
            }
            self.utilityPanelStack.addArrangedSubview(hScroll)
        }
    }

    private func renderEmojiPanel(query: String) {
        clearStack(utilityPanelStack)
        let header = UILabel()
        header.text = query.isEmpty ? "Offline CLDR Emojis (tap to insert)" : "Emoji search: \"\(query)\""
        header.font = .systemFont(ofSize: 12, weight: .medium)
        header.textColor = .secondaryLabel
        utilityPanelStack.addArrangedSubview(header)

        let emojis = searchCLDREmojis(query: query, limit: 24)
        let perRow = 8
        for rowStart in stride(from: 0, to: emojis.count, by: perRow) {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = 4
            rowStack.distribution = .fillEqually
            let slice = emojis[rowStart..<min(rowStart + perRow, emojis.count)]
            for item in slice {
                let btn = makeKeyButton(title: item.glyph, fontSize: 22)
                btn.accessibilityLabel = item.name
                btn.addAction(UIAction { [weak self] _ in
                    self?.insertDirectText(item.glyph)
                }, for: .touchUpInside)
                rowStack.addArrangedSubview(btn)
            }
            utilityPanelStack.addArrangedSubview(rowStack)
        }
    }

    private func renderClipboardPanel() {
        clearStack(utilityPanelStack)

        let headerRow = UIStackView()
        headerRow.axis = .horizontal
        headerRow.spacing = 6

        let title = UILabel()
        if !hasFullAccess {
            title.text = "Enable Full Access for Clipboard"
        } else if !clipboardCaptureEnabled {
            title.text = "Clipboard capture is OFF in KeyForge Settings"
        } else {
            title.text = "Captured Clips (OTP auto-expires 2m)"
        }
        title.font = .systemFont(ofSize: 11, weight: .medium)
        title.textColor = .secondaryLabel
        headerRow.addArrangedSubview(title)

        let captureBtn = makeKeyButton(title: "Capture", fontSize: 12, fill: theme.accentBackground, textColor: theme.accentText)
        captureBtn.isEnabled = hasFullAccess && clipboardCaptureEnabled && UIPasteboard.general.hasStrings
        captureBtn.widthAnchor.constraint(equalToConstant: 72).isActive = true
        captureBtn.addAction(UIAction { [weak self] _ in
            guard let self, self.hasFullAccess, self.clipboardCaptureEnabled else { return }
            if let text = UIPasteboard.general.string {
                self.clipboardStore.capture(text: text)
                self.renderClipboardPanel()
            }
        }, for: .touchUpInside)
        headerRow.addArrangedSubview(captureBtn)
        utilityPanelStack.addArrangedSubview(headerRow)

        let clips = clipboardStore.clips
        if clips.isEmpty {
            let empty = UILabel()
            empty.text = "No captured clips yet. Tap Capture to save current clipboard text."
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .tertiaryLabel
            empty.numberOfLines = 2
            utilityPanelStack.addArrangedSubview(empty)
        } else {
            let scroll = UIScrollView()
            scroll.showsVerticalScrollIndicator = true
            let listStack = UIStackView()
            listStack.axis = .vertical
            listStack.spacing = 4
            listStack.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(listStack)
            NSLayoutConstraint.activate([
                listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
            ])
            for clip in clips {
                let prefix = clip.pinned ? "📌 " : (clip.expiresAtEpoch != nil ? "⏱ " : "")
                let preview = String(clip.text.replacingOccurrences(of: "\n", with: " ").prefix(42))
                let btn = makeKeyButton(title: prefix + preview, fontSize: 13)
                btn.heightAnchor.constraint(equalToConstant: 32).isActive = true
                btn.contentHorizontalAlignment = .leading
                btn.addAction(UIAction { [weak self] _ in
                    self?.insertDirectText(clip.text)
                }, for: .touchUpInside)
                let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleClipLongPress(_:)))
                btn.accessibilityIdentifier = clip.id
                btn.addGestureRecognizer(lp)
                listStack.addArrangedSubview(btn)
            }
            utilityPanelStack.addArrangedSubview(scroll)
        }
    }

    @objc private func handleClipLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let clipID = gesture.view?.accessibilityIdentifier else { return }
        presentInlineActionSheet(title: "Clipboard Item", actions: [
            ("Pin / Unpin", false, { [weak self] in
                self?.clipboardStore.togglePin(id: clipID)
                self?.renderClipboardPanel()
            }),
            ("Delete", true, { [weak self] in
                self?.clipboardStore.delete(id: clipID)
                self?.renderClipboardPanel()
            })
        ])
    }

    private func presentInlineActionSheet(title: String, actions: [(title: String, destructive: Bool, handler: () -> Void)]) {
        inlineActionOverlay?.removeFromSuperview()
        guard let rootView = view else { return }
        let overlay = UIView()
        overlay.backgroundColor = theme.background.withAlphaComponent(0.96)
        overlay.layer.cornerRadius = 12
        overlay.layer.borderWidth = 0.5
        overlay.layer.borderColor = theme.secondaryText.withAlphaComponent(0.3).cgColor
        overlay.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLbl.textColor = theme.keyText
        titleLbl.textAlignment = .center
        stack.addArrangedSubview(titleLbl)

        let btnRow = UIStackView()
        btnRow.axis = .horizontal
        btnRow.spacing = 6
        btnRow.distribution = .fillEqually
        for item in actions {
            let fill = item.destructive ? UIColor.systemRed : theme.accentBackground
            let btn = makeKeyButton(title: item.title, fontSize: 12, fill: fill, textColor: .white)
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
            btn.addAction(UIAction { [weak self] _ in
                self?.inlineActionOverlay?.removeFromSuperview()
                self?.inlineActionOverlay = nil
                item.handler()
            }, for: .touchUpInside)
            btnRow.addArrangedSubview(btn)
        }
        let cancelBtn = makeKeyButton(title: "Cancel", fontSize: 12, fill: theme.specialKeyBackground, textColor: theme.keyText)
        cancelBtn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        cancelBtn.addAction(UIAction { [weak self] _ in
            self?.inlineActionOverlay?.removeFromSuperview()
            self?.inlineActionOverlay = nil
        }, for: .touchUpInside)
        btnRow.addArrangedSubview(cancelBtn)
        stack.addArrangedSubview(btnRow)

        overlay.addSubview(stack)
        rootView.addSubview(overlay)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -10),
            overlay.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 12),
            overlay.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -12),
            overlay.centerYAnchor.constraint(equalTo: rootView.centerYAnchor)
        ])
        inlineActionOverlay = overlay
    }

    private func clearStack(_ stack: UIStackView) {
        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
    }

    // MARK: - Key Rows & Developer / Raw Code Layer

    private func toggleDevCodeMode() {
        if keyboardMode == .devCode {
            keyboardMode = .letters
            isRawCodeMode = false
        } else {
            keyboardMode = .devCode
            isRawCodeMode = true
            isShiftActive = false
            isCapsLock = false
        }
        devModeButton.backgroundColor = isRawCodeMode ? .systemBlue : .tertiarySystemBackground
        devModeButton.setTitleColor(isRawCodeMode ? .white : .label, for: .normal)
        if activePanel != .keyboard {
            togglePanel(.keyboard)
        }
        rebuildKeyRows()
        updateStatusBanner()
    }

    private func rebuildKeyRows() {
        clearStack(keyGridStack)
        letterButtons.removeAll(keepingCapacity: true)

        let rows: [String]
        switch keyboardMode {
        case .letters:
            rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .symbols:
            rows = ["1234567890", "-/:;()$&@\"", ".,?!'=+"]
        case .symbolsMore:
            rows = ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'`\""]
        case .devCode:
            rows = ["[](){}<>|~", "`\"'=+-*/\\_", ".,:;!?@#&^"]
        }

        for (rowIdx, row) in rows.enumerated() {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = keySpacing
            rowStack.distribution = .fillEqually

            if rowIdx == 2 {
                let shiftTitle: String
                switch keyboardMode {
                case .letters: shiftTitle = isCapsLock ? "⇪" : "⇧"
                case .symbols: shiftTitle = "#+="
                case .symbolsMore: shiftTitle = "123"
                case .devCode: shiftTitle = "ABC"
                }
                let shiftHighlighted = (keyboardMode == .letters && (isShiftActive || isCapsLock))
                shiftButton.setTitle(shiftTitle, for: .normal)
                shiftButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
                shiftButton.backgroundColor = shiftHighlighted ? theme.accentBackground : theme.specialKeyBackground
                shiftButton.setTitleColor(shiftHighlighted ? theme.accentText : theme.keyText, for: .normal)
                shiftButton.layer.cornerRadius = keyCornerRadius
                shiftButton.accessibilityLabel = (keyboardMode == .letters) ? "Shift" : shiftTitle
                shiftButton.accessibilityTraits = .keyboardKey
                shiftButton.removeTarget(nil, action: nil, for: .allEvents)
                shiftButton.addTarget(self, action: #selector(handleShiftTap), for: .touchUpInside)
                rowStack.addArrangedSubview(shiftButton)
            }

            for ch in row {
                let raw = String(ch)
                let display = (keyboardMode == .letters && (isShiftActive || isCapsLock)) ? raw.uppercased() : raw
                let altSymbol = (keyboardMode == .letters) ? longPressSymbols[raw] : nil
                let btn = makeKeyButton(title: display, subLabel: showSubLabels ? altSymbol : nil, showPop: true)
                if keyboardMode == .letters {
                    letterButtons.append((button: btn, base: raw))
                }
                btn.addAction(UIAction { [weak self, weak btn] _ in
                    guard let self, let btn, let title = btn.currentTitle else { return }
                    if self.keyboardMode == .letters,
                       self.adaptiveLearningEnabled,
                       !self.isSecureOrNoAutocorrectField(),
                       let engine = self.engineBox?.pointer,
                       let ascii = title.lowercased().utf8.first,
                       self.keyGridContainer.bounds.width > 1,
                       self.keyGridContainer.bounds.height > 1 {
                        let center = btn.convert(CGPoint(x: btn.bounds.midX, y: btn.bounds.midY), to: self.keyGridContainer)
                        let nx = Float(min(max(center.x / self.keyGridContainer.bounds.width, 0), 1))
                        let ny = Float(min(max(center.y / max(1, self.keyGridContainer.bounds.height * 0.75), 0), 1))
                        _ = kf_engine_record_tap_confirmed(engine, UInt32(ascii), nx, ny)
                    }
                    self.handleLetterTap(title)
                }, for: .touchUpInside)
                if let alt = altSymbol {
                    let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleKeyLongPress(_:)))
                    lp.minimumPressDuration = 0.35
                    (btn as? KeyCapButton)?.secondarySymbol = alt
                    btn.addGestureRecognizer(lp)
                }
                rowStack.addArrangedSubview(btn)
            }

            if rowIdx == 2 {
                let deleteButton = makeKeyButton(title: "⌫", fontSize: 17, fill: theme.specialKeyBackground, textColor: theme.keyText)
                deleteButton.accessibilityLabel = "Delete"
                deleteButton.addAction(UIAction { [weak self] _ in
                    self?.handleBackspaceTap()
                }, for: .touchUpInside)
                let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleBackspaceSwipeLeft))
                swipeLeft.direction = .left
                deleteButton.addGestureRecognizer(swipeLeft)
                let holdDelete = UILongPressGestureRecognizer(target: self, action: #selector(handleBackspaceLongPress(_:)))
                holdDelete.minimumPressDuration = 0.35
                deleteButton.addGestureRecognizer(holdDelete)
                rowStack.addArrangedSubview(deleteButton)
            }

            keyGridStack.addArrangedSubview(rowStack)
        }

        // Bottom control row
        let bottomRow = UIStackView()
        bottomRow.axis = .horizontal
        bottomRow.spacing = 6
        bottomRow.distribution = .fill

        layerButton.setTitle(keyboardMode == .letters ? "123" : "ABC", for: .normal)
        layerButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        layerButton.backgroundColor = theme.specialKeyBackground
        layerButton.setTitleColor(theme.keyText, for: .normal)
        layerButton.layer.cornerRadius = keyCornerRadius
        layerButton.accessibilityLabel = keyboardMode == .letters ? "Numbers and Symbols" : "Letters"
        layerButton.accessibilityTraits = .keyboardKey
        layerButton.removeTarget(nil, action: nil, for: .allEvents)
        layerButton.addTarget(self, action: #selector(handleLayerToggle), for: .touchUpInside)
        bottomRow.addArrangedSubview(layerButton)

        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.backgroundColor = theme.specialKeyBackground
        globeButton.tintColor = theme.keyText
        globeButton.layer.cornerRadius = keyCornerRadius
        globeButton.accessibilityLabel = "Next Keyboard"
        globeButton.accessibilityTraits = .keyboardKey
        globeButton.removeTarget(nil, action: nil, for: .allEvents)
        globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        bottomRow.addArrangedSubview(globeButton)

        let spaceButton = makeKeyButton(title: isRawCodeMode ? "raw space" : "space", fontSize: 14)
        spaceButton.addAction(UIAction { [weak self] _ in
            self?.handleSpaceTap()
        }, for: .touchUpInside)
        let spacePan = UIPanGestureRecognizer(target: self, action: #selector(handleSpacebarTrackpad(_:)))
        spaceButton.addGestureRecognizer(spacePan)
        bottomRow.addArrangedSubview(spaceButton)

        let periodButton = makeKeyButton(title: ".", fontSize: 20, subLabel: "*", fill: theme.specialKeyBackground, textColor: theme.keyText)
        periodButton.accessibilityLabel = "Period and Quick Symbols"
        periodButton.widthAnchor.constraint(equalToConstant: 40).isActive = true
        periodButton.addAction(UIAction { [weak self] _ in
            self?.triggerKeyHaptic()
            self?.insertDirectText(".")
        }, for: .touchUpInside)
        let periodLP = UILongPressGestureRecognizer(target: self, action: #selector(handlePeriodLongPress(_:)))
        periodLP.minimumPressDuration = 0.25
        periodButton.addGestureRecognizer(periodLP)
        bottomRow.addArrangedSubview(periodButton)

        returnButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        returnButton.backgroundColor = theme.accentBackground
        returnButton.setTitleColor(theme.accentText, for: .normal)
        returnButton.layer.cornerRadius = keyCornerRadius
        returnButton.accessibilityTraits = .keyboardKey
        returnButton.removeTarget(nil, action: nil, for: .allEvents)
        returnButton.addTarget(self, action: #selector(handleReturnTap), for: .touchUpInside)
        bottomRow.addArrangedSubview(returnButton)

        if !didInstallControlWidthConstraints {
            didInstallControlWidthConstraints = true
            layerButton.widthAnchor.constraint(equalToConstant: 48).isActive = true
            globeButton.widthAnchor.constraint(equalToConstant: 42).isActive = true
            returnButton.widthAnchor.constraint(equalToConstant: 74).isActive = true
        }

        keyGridStack.addArrangedSubview(bottomRow)
        updateGlobeButtonVisibility()
        applyTextInputTraits()
    }

    private func makeKeyButton(
        title: String,
        fontSize: CGFloat = 18,
        subLabel: String? = nil,
        showPop: Bool = false,
        fill: UIColor? = nil,
        textColor: UIColor? = nil
    ) -> UIButton {
        let button = KeyCapButton(type: .system)
        button.configure(
            title: title,
            fontSize: fontSize,
            fill: fill ?? theme.keyBackground,
            textColor: textColor ?? theme.keyText,
            secondaryText: theme.secondaryText,
            cornerRadius: keyCornerRadius,
            styleID: keycapStyle,
            showBorder: showKeyBorders,
            subLabel: subLabel
        )
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, let button else { return }
            self.animateKeyDown(button, popText: showPop ? button.currentTitle : nil)
        }, for: .touchDown)
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, let button else { return }
            self.animateKeyUp(button)
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        button.accessibilityTraits = .keyboardKey
        return button
    }

    private func animateKeyDown(_ button: UIButton, popText: String?) {
        if let cap = button as? KeyCapButton {
            cap.setDepressed(true)
        } else if !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.05, delay: 0, options: [.allowUserInteraction]) {
                button.transform = CGAffineTransform(scaleX: 0.93, y: 0.93)
                button.alpha = 0.82
            }
        }
        if showKeyPopups, textDocumentProxy.isSecureTextEntry != true, let pop = popText, pop.count == 1, let rootView = view {
            keyPopPreview.show(character: pop, above: button, in: rootView, theme: theme)
        }
    }

    private func animateKeyUp(_ button: UIButton) {
        keyPopPreview.hide()
        if let cap = button as? KeyCapButton {
            cap.setDepressed(false)
        } else if !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.08, delay: 0, options: [.allowUserInteraction]) {
                button.transform = .identity
                button.alpha = 1.0
            }
        }
    }

    @objc private func handlePeriodLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard let rootView = view, let sourceBtn = gesture.view else { return }
        switch gesture.state {
        case .began:
            triggerKeyHaptic()
            symbolPopupView?.removeFromSuperview()
            let popup = SymbolPopupView()
            popup.configure(
                symbols: periodPopupSymbols,
                background: theme.keyBackground,
                textColor: theme.keyText,
                accentColor: theme.accentBackground
            )
            let popupWidth = min(rootView.bounds.width - 16, CGFloat(max(periodPopupSymbols.count, 5)) * 34 + 12)
            let popupHeight: CGFloat = 42
            let btnFrame = sourceBtn.convert(sourceBtn.bounds, to: rootView)
            let x = min(max(btnFrame.midX - popupWidth / 2, 8), rootView.bounds.width - popupWidth - 8)
            let y = max(4, btnFrame.minY - popupHeight - 6)
            popup.frame = CGRect(x: x, y: y, width: popupWidth, height: popupHeight)
            rootView.addSubview(popup)
            symbolPopupView = popup
            let pt = gesture.location(in: popup)
            popup.updateSelection(atXInSelf: pt.x)
        case .changed:
            if let popup = symbolPopupView {
                let pt = gesture.location(in: popup)
                popup.updateSelection(atXInSelf: pt.x)
            }
        case .ended:
            if let sym = symbolPopupView?.selectedSymbol {
                triggerKeyHaptic()
                insertDirectText(sym)
            }
            symbolPopupView?.removeFromSuperview()
            symbolPopupView = nil
        default:
            symbolPopupView?.removeFromSuperview()
            symbolPopupView = nil
        }
    }

    private func triggerKeyHaptic(strong: Bool = false) {
        guard hapticStrength != "off", !UIAccessibility.isReduceMotionEnabled else { return }
        let style: UIImpactFeedbackGenerator.FeedbackStyle = (strong || hapticStrength == "medium") ? .medium : .light
        if hapticGenerator == nil {
            hapticGenerator = UIImpactFeedbackGenerator(style: style)
            hapticGenerator?.prepare()
        }
        hapticGenerator?.impactOccurred(intensity: strong ? 0.95 : 0.65)
    }

    // MARK: - UITextInputTraits Compliance

    private func isSecureOrNoAutocorrectField() -> Bool {
        if isRawCodeMode {
            return true
        }
        if textDocumentProxy.isSecureTextEntry == true {
            return true
        }
        if textDocumentProxy.autocorrectionType == .no {
            return true
        }
        if let contentType = textDocumentProxy.textContentType ?? nil {
            let sensitive: Set<UITextContentType> = [
                .oneTimeCode, .creditCardNumber, .username, .password,
                .newPassword, .emailAddress, .telephoneNumber
            ]
            if sensitive.contains(contentType) {
                return true
            }
        }
        if let kbType = textDocumentProxy.keyboardType {
            switch kbType {
            case .numberPad, .phonePad, .decimalPad, .emailAddress, .URL, .asciiCapableNumberPad:
                return true
            default:
                break
            }
        }
        return false
    }

    private func applyTextInputTraits() {
        let title: String
        switch textDocumentProxy.returnKeyType {
        case .go: title = "go"
        case .search, .google, .yahoo: title = "search"
        case .send: title = "send"
        case .done: title = "done"
        case .next: title = "next"
        case .join: title = "join"
        case .route: title = "route"
        case .continue: title = "continue"
        default: title = "return"
        }
        returnButton.setTitle(title, for: .normal)

        if let kbType = textDocumentProxy.keyboardType, kbType != lastAppliedKeyboardType {
            lastAppliedKeyboardType = kbType
            switch kbType {
            case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
                if keyboardMode == .letters {
                    keyboardMode = .symbols
                    rebuildKeyRows()
                }
            default:
                break
            }
        }

        if !isCapsLock && !isRawCodeMode && keyboardMode == .letters {
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let shouldCap: Bool
            switch textDocumentProxy.autocapitalizationType {
            case .allCharacters: shouldCap = true
            case .words: shouldCap = before.isEmpty || before.last?.isWhitespace == true
            case .sentences:
                let trimmed = before.trimmingCharacters(in: .whitespaces)
                shouldCap = trimmed.isEmpty || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?")
            default: shouldCap = false
            }
            if shouldCap != isShiftActive {
                isShiftActive = shouldCap
                updateKeyCapsOnly()
            }
        }
    }

    private func updateKeyCapsOnly() {
        let upper = (keyboardMode == .letters && (isShiftActive || isCapsLock))
        let shiftTitle: String
        switch keyboardMode {
        case .letters: shiftTitle = isCapsLock ? "⇪" : "⇧"
        case .symbols: shiftTitle = "#+="
        case .symbolsMore: shiftTitle = "123"
        case .devCode: shiftTitle = "ABC"
        }
        shiftButton.setTitle(shiftTitle, for: .normal)
        shiftButton.backgroundColor = upper ? theme.accentBackground : theme.specialKeyBackground
        shiftButton.setTitleColor(upper ? theme.accentText : theme.keyText, for: .normal)
        for pair in letterButtons {
            let title = upper ? pair.base.uppercased() : pair.base
            if pair.button.currentTitle != title {
                UIView.performWithoutAnimation {
                    pair.button.setTitle(title, for: .normal)
                    pair.button.layoutIfNeeded()
                }
            }
        }
    }

    private func applySmartCasing(_ word: String, sourceTyped: String? = nil) -> String {
        guard !isRawCodeMode, !word.isEmpty else { return word }
        let lower = word.lowercased()
        if lower == "i" { return "I" }
        if lower == "i'm" || lower == "i've" || lower == "i'd" || lower == "i'll" {
            return "I" + word.dropFirst()
        }
        if isCapsLock {
            return word.uppercased()
        }
        if let src = sourceTyped, src.count >= 2, src.allSatisfy({ !$0.isLetter || $0.isUppercase }) {
            return word.uppercased()
        }
        // Preserve canonical mixed-case / acronym words ("iOS", "iPhone", "GitHub", "API").
        if word.dropFirst().contains(where: { $0.isUppercase }) {
            return word
        }
        if isShiftActive || (sourceTyped?.first?.isUppercase == true) {
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return word
    }

    private func updateGlobeButtonVisibility() {
        globeButton.isHidden = !needsInputModeSwitchKey
    }

    // MARK: - Key Actions & Smart Typing

    private func insertDirectText(_ text: String) {
        confirmPendingSwipeIfAny()
        pendingSwipeRecovery = nil
        lastAutocorrect = nil
        lastSwipeDeletedWord = nil

        // Smart punctuation spacing: collapse trailing auto-space so "dude " + "." becomes "dude. "
        let closingPunct: Set<String> = [".", ",", "?", "!", ":", ";"]
        if didInsertAutoSpace, !isRawCodeMode, closingPunct.contains(text) {
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            if before.hasSuffix(" ") {
                textDocumentProxy.deleteBackward()
                textDocumentProxy.insertText(text + " ")
                didInsertAutoSpace = false
                applyTextInputTraits()
                refreshSuggestions()
                return
            }
        }
        didInsertAutoSpace = false
        textDocumentProxy.insertText(text)
        applyTextInputTraits()
        refreshSuggestions()
    }

    private func handleLetterTap(_ char: String) {
        triggerKeyHaptic()
        confirmPendingSwipeIfAny()
        pendingSwipeRecovery = nil
        lastAutocorrect = nil
        lastSwipeDeletedWord = nil
        didInsertAutoSpace = false
        textDocumentProxy.insertText(char)
        if keyboardMode == .letters && isShiftActive && !isCapsLock {
            isShiftActive = false
            updateKeyCapsOnly()
        }
        refreshSuggestions()
    }

    @objc private func handleKeyLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let btn = gesture.view as? KeyCapButton,
              let symbol = btn.secondarySymbol else { return }
        insertDirectText(symbol)
    }

    @objc private func handleShiftTap() {
        triggerKeyHaptic(strong: true)
        // Gboard-style Shift-cycle on selected text: word -> Word -> WORD -> word
        if let selected = textDocumentProxy.selectedText, !selected.isEmpty {
            let next: String
            if selected == selected.lowercased() {
                next = selected.prefix(1).uppercased() + selected.dropFirst().lowercased()
            } else if selected != selected.uppercased() {
                next = selected.uppercased()
            } else {
                next = selected.lowercased()
            }
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(next)
            return
        }
        switch keyboardMode {
        case .symbols:
            keyboardMode = .symbolsMore
            rebuildKeyRows()
            return
        case .symbolsMore:
            keyboardMode = .symbols
            rebuildKeyRows()
            return
        case .devCode:
            keyboardMode = .letters
            isRawCodeMode = false
            rebuildKeyRows()
            return
        case .letters:
            break
        }
        if isShiftActive && !isCapsLock {
            isCapsLock = true
        } else if isCapsLock {
            isCapsLock = false
            isShiftActive = false
        } else {
            isShiftActive = true
        }
        updateKeyCapsOnly()
    }

    @objc private func handleLayerToggle() {
        triggerKeyHaptic(strong: true)
        keyboardMode = (keyboardMode == .letters) ? .symbols : .letters
        if keyboardMode == .letters {
            isRawCodeMode = false
            devModeButton.backgroundColor = .tertiarySystemBackground
            devModeButton.setTitleColor(.label, for: .normal)
        }
        rebuildKeyRows()
    }

    @objc private func handleReturnTap() {
        triggerKeyHaptic(strong: true)
        lastAutocorrect = nil
        suppressedAutocorrectWord = nil
        textDocumentProxy.insertText("\n")
        applyTextInputTraits()
        refreshSuggestions()
    }

    private func handleSpaceTap() {
        triggerKeyHaptic()
        let now = Date.timeIntervalSinceReferenceDate
        let before = textDocumentProxy.documentContextBeforeInput ?? ""

        // 1. Offline prefix-trie text expansion (e.g. //iso, //date, //shrug, custom snippets)
        if let exp = pendingExpansion, before.hasSuffix(exp.trigger) {
            for _ in exp.trigger {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText(exp.expansion + " ")
            pendingExpansion = nil
            refreshSuggestions()
            return
        }

        // 2. Double-space-to-period (disabled in Raw Code Mode)
        if !isRawCodeMode, now - lastSpaceTime < 0.35, before.hasSuffix(" "), !before.hasSuffix("  ") {
            let trimmed = before.dropLast()
            if let lastChar = trimmed.last, lastChar.isLetter || lastChar.isNumber {
                textDocumentProxy.deleteBackward()
                textDocumentProxy.insertText(". ")
                lastSpaceTime = 0
                if !isCapsLock && keyboardMode == .letters && textDocumentProxy.autocapitalizationType != UITextAutocapitalizationType.none {
                    isShiftActive = true
                    updateKeyCapsOnly()
                }
                refreshSuggestions()
                return
            }
        }
        lastSpaceTime = now

        // 3. Apply autocorrect only when Rust explicitly approves and field allows it
        didInsertAutoSpace = false
        let currentWord = extractCurrentWord(from: before)
        let prevWord = extractPreviousWord(from: before)
        let isSuppressedByRevert = (suppressedAutocorrectWord == currentWord)
        suppressedAutocorrectWord = nil
        if shouldAutocorrectCurrent,
           !isSuppressedByRevert,
           !isSecureOrNoAutocorrectField(),
           let rawReplacement = currentCandidates.first,
           !currentWord.isEmpty,
           rawReplacement != currentWord {
            let replacement = applySmartCasing(rawReplacement, sourceTyped: currentWord)
            for _ in currentWord {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText(replacement + " ")
            lastAutocorrect = (raw: currentWord, replaced: replacement)
            pushLocalUndo(.autocorrect(raw: currentWord, replaced: replacement))
            learnWordIfPermitted(replacement)
            recordBigramIfPermitted(prev: prevWord, next: replacement)
        } else {
            textDocumentProxy.insertText(" ")
            if !currentWord.isEmpty {
                learnWordIfPermitted(currentWord)
                recordBigramIfPermitted(prev: prevWord, next: currentWord)
                tryRetroactiveRepair(afterInsertingWord: currentWord)
            }
        }
        // Auto-return from 123 / #+= symbol layers back to ABC after Space (never in Dev/Raw Code Mode).
        if keyboardMode == .symbols || keyboardMode == .symbolsMore {
            keyboardMode = .letters
            rebuildKeyRows()
        }
        applyTextInputTraits()
        refreshSuggestions()
    }

    private func handleBackspaceTap() {
        triggerKeyHaptic(strong: true)
        retroRepairCandidate = nil
        // 1. Gboard-style whole-word delete immediately after a swiped word + keep runner-ups visible.
        if let swiped = lastSwipedInsert {
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let matchLen: Int
            if before.hasSuffix(swiped.fullText) {
                matchLen = swiped.fullText.count
            } else if before.hasSuffix(swiped.word + " ") {
                matchLen = (swiped.word + " ").count
            } else {
                matchLen = 0
            }
            lastSwipedInsert = nil
            if matchLen > 0 {
                for _ in 0..<matchLen {
                    textDocumentProxy.deleteBackward()
                }
                recordSwipeRejectedIfPermitted(word: swiped.word)
                pushLocalUndo(.swipeDelete(deleted: swiped.word))
                if !swiped.alternatives.isEmpty {
                    pendingSwipeRecovery = (
                        alternatives: swiped.alternatives,
                        xs: swiped.xs,
                        ys: swiped.ys,
                        prevWord: swiped.prevWord
                    )
                    currentCandidates = swiped.alternatives
                    shouldAutocorrectCurrent = false
                    renderSuggestionChips()
                } else {
                    refreshSuggestions()
                }
                return
            }
        }
        pendingSwipeRecovery = nil

        // 2. Single Backspace immediately reverts the last tap autocorrect back to raw typed word.
        if let revert = lastAutocorrect {
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let expected = revert.replaced + " "
            if before.hasSuffix(expected) {
                for _ in expected {
                    textDocumentProxy.deleteBackward()
                }
                textDocumentProxy.insertText(revert.raw)
                suppressedAutocorrectWord = revert.raw
                lastAutocorrect = nil
                refreshSuggestions()
                return
            }
            lastAutocorrect = nil
        }
        textDocumentProxy.deleteBackward()
        refreshSuggestions()
    }

    @objc private func handleBackspaceLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            backspaceRepeatTask?.cancel()
            backspaceRepeatTask = Task { @MainActor [weak self] in
                var tick = 0
                while !Task.isCancelled {
                    guard let self else { break }
                    if tick < 10 {
                        self.textDocumentProxy.deleteBackward()
                        tick += 1
                        try? await Task.sleep(for: .milliseconds(85))
                    } else {
                        let before = self.textDocumentProxy.documentContextBeforeInput ?? ""
                        let trimmed = before.reversed().drop(while: { $0 == " " })
                        let wordLen = trimmed.prefix(while: { !$0.isWhitespace }).count
                        let spaces = before.count - trimmed.count
                        let delCount = max(1, wordLen + spaces)
                        for _ in 0..<delCount {
                            self.textDocumentProxy.deleteBackward()
                        }
                        try? await Task.sleep(for: .milliseconds(110))
                    }
                }
            }
        case .ended, .cancelled, .failed:
            backspaceRepeatTask?.cancel()
            backspaceRepeatTask = nil
            refreshSuggestions()
        default:
            break
        }
    }

    @objc private func handleBackspaceSwipeLeft() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let trimmed = before.reversed().drop(while: { $0 == " " })
        let wordChars = trimmed.prefix(while: { !$0.isWhitespace })
        let word = String(wordChars.reversed())
        guard !word.isEmpty else { return }

        let trailingSpaces = before.count - trimmed.count
        let totalDelete = word.count + trailingSpaces
        for _ in 0..<totalDelete {
            textDocumentProxy.deleteBackward()
        }
        lastSwipeDeletedWord = word
        pushLocalUndo(.swipeDelete(deleted: word))
        renderRestoreChip(word: word)
    }

    // MARK: - Scoped Editing Toolbar & Spacebar Trackpad

    @objc private func handleSpacebarTrackpad(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            spaceDragAccumulator = 0
        case .changed:
            let dx = gesture.translation(in: gesture.view).x
            gesture.setTranslation(.zero, in: gesture.view)
            spaceDragAccumulator += dx
            let step: CGFloat = 10
            while spaceDragAccumulator >= step {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
                spaceDragAccumulator -= step
            }
            while spaceDragAccumulator <= -step {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
                spaceDragAccumulator += step
            }
        default:
            spaceDragAccumulator = 0
        }
    }

    private func moveCursorByWord(left: Bool) {
        if left {
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let word = extractCurrentWord(from: before)
            let offset = max(1, word.utf16.count + 1)
            textDocumentProxy.adjustTextPosition(byCharacterOffset: -offset)
        } else {
            let after = textDocumentProxy.documentContextAfterInput ?? ""
            let nextWord = after.prefix(while: { !$0.isWhitespace })
            let offset = max(1, nextWord.utf16.count + 1)
            textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        }
    }

    private func performGraphemeSafeForwardDelete() {
        if let selected = textDocumentProxy.selectedText, !selected.isEmpty {
            textDocumentProxy.deleteBackward()
            return
        }
        guard let after = textDocumentProxy.documentContextAfterInput,
              let firstGrapheme = after.first else {
            return
        }
        let utf16Len = String(firstGrapheme).utf16.count
        textDocumentProxy.adjustTextPosition(byCharacterOffset: utf16Len)
        textDocumentProxy.deleteBackward()
    }

    private func pushLocalUndo(_ edit: LocalEdit) {
        if localUndoRing.count >= 16 {
            localUndoRing.removeFirst()
        }
        localUndoRing.append(edit)
    }

    private func performLocalUndo() {
        guard let last = localUndoRing.popLast() else { return }
        switch last {
        case let .autocorrect(raw, replaced):
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            if before.hasSuffix(replaced + " ") {
                for _ in (replaced + " ") {
                    textDocumentProxy.deleteBackward()
                }
                textDocumentProxy.insertText(raw + " ")
            }
        case let .swipeDelete(deleted):
            textDocumentProxy.insertText(deleted + " ")
        }
        refreshSuggestions()
    }

    // MARK: - Geometric Swipe Gesture

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UIPanGestureRecognizer,
              gestureRecognizer.view === keyGridContainer else {
            return true
        }
        guard keyboardMode == .letters, !isSecureOrNoAutocorrectField() else {
            return false
        }
        let hitView = keyGridStack.hitTest(gestureRecognizer.location(in: keyGridStack), with: nil)
        guard let btn = hitView as? UIButton else { return false }
        return letterButtons.contains(where: { $0.button === btn })
    }

    @objc private func handleKeyGridSwipe(_ gesture: UIPanGestureRecognizer) {
        guard keyboardMode == .letters, !isSecureOrNoAutocorrectField() else { return }
        let loc = gesture.location(in: keyGridContainer)
        let bounds = keyGridContainer.bounds
        // Map y onto the 3 letter rows (top 75% of the 4-row grid) to match Rust QWERTY anchors.
        let letterGridHeight = max(1.0, bounds.height * 0.75)
        guard bounds.width > 1, bounds.height > 1 else { return }

        switch gesture.state {
        case .began:
            swipeStartPoint = loc
            isPerKeyFlickActive = false
            isWordSwipeActive = false
            let hitView = keyGridStack.hitTest(gesture.location(in: keyGridStack), with: nil)
            let hitBtn = hitView as? KeyCapButton
            swipeOriginLetter = hitBtn?.currentTitle
            swipeOriginSecondarySymbol = hitBtn?.secondarySymbol
            swipePointsX.removeAll(keepingCapacity: true)
            swipePointsY.removeAll(keepingCapacity: true)
            swipePointsX.append(Float(min(max(loc.x / bounds.width, 0), 1)))
            swipePointsY.append(Float(min(max(loc.y / letterGridHeight, 0), 1)))
        case .changed:
            let dx = loc.x - swipeStartPoint.x
            let dy = loc.y - swipeStartPoint.y
            let travel = hypot(dx, dy)

            // Separate per-key vertical flick from multi-key word swipe cleanly.
            if !isWordSwipeActive, flickDirection != "off", swipeOriginSecondarySymbol != nil {
                let verticalMatch = (flickDirection == "up" && dy < -18) || (flickDirection == "down" && dy > 18)
                if verticalMatch && abs(dy) > 1.7 * abs(dx) && abs(dx) < 28 {
                    isPerKeyFlickActive = true
                    return
                }
            }

            if !isPerKeyFlickActive && travel >= 15.0 {
                keyPopPreview.hide()
                if !isWordSwipeActive {
                    isWordSwipeActive = true
                    if trailEnabled {
                        swipeTrailView.beginTrail(at: swipeStartPoint)
                    }
                }
                if trailEnabled {
                    swipeTrailView.appendPoint(loc)
                }
                if swipePointsX.count < 512 {
                    swipePointsX.append(Float(min(max(loc.x / bounds.width, 0), 1)))
                    swipePointsY.append(Float(min(max(loc.y / letterGridHeight, 0), 1)))
                }
            }
        case .ended:
            if isPerKeyFlickActive, let secondary = swipeOriginSecondarySymbol {
                triggerKeyHaptic()
                insertDirectText(secondary)
                isPerKeyFlickActive = false
                swipeOriginLetter = nil
                swipeOriginSecondarySymbol = nil
                return
            }
            // Recover 10-14 pt fast thumb taps whose button touch was cancelled by swipePan.
            if !isWordSwipeActive {
                let origin = swipeOriginLetter
                swipeOriginLetter = nil
                swipeOriginSecondarySymbol = nil
                if let letter = origin, letter.count == 1 {
                    handleLetterTap(letter)
                }
                return
            }
            if swipePointsX.count < 512 {
                swipePointsX.append(Float(min(max(loc.x / bounds.width, 0), 1)))
                swipePointsY.append(Float(min(max(loc.y / letterGridHeight, 0), 1)))
            }
            if trailEnabled {
                swipeTrailView.endTrail()
            }
            isWordSwipeActive = false
            isPerKeyFlickActive = false
            swipeOriginLetter = nil
            swipeOriginSecondarySymbol = nil

            guard swipePointsX.count >= 2, let engine = engineBox?.pointer else { return }
            let beforeSwipe = textDocumentProxy.documentContextBeforeInput ?? ""
            let (prevWord, prev2Word) = extractPreviousTwoWords(from: beforeSwipe)
            var buf = [CChar](repeating: 0, count: 512)
            let rc: Int32 = swipePointsX.withUnsafeBufferPointer { xPtr in
                swipePointsY.withUnsafeBufferPointer { yPtr in
                    prevWord.withCString { prevCStr in
                        prev2Word.withCString { prev2CStr in
                            kf_engine_decode_swipe_ctx(engine, xPtr.baseAddress, yPtr.baseAddress, swipePointsX.count, prevCStr, prev2CStr, &buf, buf.count)
                        }
                    }
                }
            }
            if rc == KF_OK, let payload = decodeSuggestionJSON(buf), let rawTop = payload.candidates.first {
                confirmPendingSwipeIfAny()
                pendingSwipeRecovery = nil
                let top = applySmartCasing(rawTop)
                let before = textDocumentProxy.documentContextBeforeInput ?? ""
                let prefixSpace = (!before.isEmpty && !before.hasSuffix(" ") && !before.hasSuffix("\n")) ? " " : ""
                let fullText = prefixSpace + top + " "
                textDocumentProxy.insertText(fullText)
                didInsertAutoSpace = true
                if isShiftActive && !isCapsLock {
                    isShiftActive = false
                    updateKeyCapsOnly()
                }
                tryRetroactiveRepair(afterInsertingWord: top)
                let alts = Array(payload.candidates.dropFirst()).map { applySmartCasing($0) }
                retroRepairCandidate = alts.first.map { (prev2: prevWord, chosen: top, alt: $0) }
                lastSwipedInsert = (
                    word: top,
                    fullText: fullText,
                    alternatives: alts,
                    xs: swipePointsX,
                    ys: swipePointsY,
                    prevWord: prevWord
                )
                var swipeChips = [top] + alts
                if !isRawCodeMode, let emoji = predictInlineEmoji(word: top) {
                    if swipeChips.count >= 3 {
                        swipeChips[2] = emoji
                    } else {
                        swipeChips.append(emoji)
                    }
                }
                currentCandidates = swipeChips
                shouldAutocorrectCurrent = false
                renderSuggestionChips()
            }
        default:
            swipeTrailView.clearImmediately()
            isWordSwipeActive = false
            isPerKeyFlickActive = false
            swipeOriginSecondarySymbol = nil
        }
    }

    // MARK: - Rust Suggestions, Inline Calc, Text Expansion & Emoji Prediction

    private func refreshSuggestions() {
        pendingCalcResult = nil
        pendingExpansion = nil

        if textDocumentProxy.isSecureTextEntry == true {
            currentCandidates = []
            shouldAutocorrectCurrent = false
            renderSuggestionChips()
            return
        }
        guard let engine = engineBox?.pointer else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""

        // 1. Check inline calculator / unit / timezone conversion ending in '='
        if before.hasSuffix("="), let line = before.split(separator: "\n").last {
            var calcBuf = [CChar](repeating: 0, count: 128)
            let rc = String(line).withCString { cStr in
                kf_utils_eval_inline(cStr, &calcBuf, calcBuf.count)
            }
            if rc == KF_OK {
                let answer = decodeCString(calcBuf)
                pendingCalcResult = answer
                currentCandidates = ["= " + answer]
                shouldAutocorrectCurrent = false
                renderSuggestionChips()
                return
            }
        }

        let prefix = extractCurrentWord(from: before)

        // 2. Check offline prefix-trie text expansion (//iso, //date, custom snippets)
        if prefix.hasPrefix("//") {
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: Date())
            var expBuf = [CChar](repeating: 0, count: 4096)
            let rc = prefix.withCString { cStr in
                kf_engine_expand_trigger(
                    engine,
                    cStr,
                    Int32(comps.year ?? 2026),
                    UInt32(comps.month ?? 1),
                    UInt32(comps.day ?? 1),
                    UInt32(comps.hour ?? 0),
                    UInt32(comps.minute ?? 0),
                    &expBuf,
                    expBuf.count
                )
            }
            if rc == KF_OK {
                let expanded = decodeCString(expBuf)
                pendingExpansion = (trigger: prefix, expansion: expanded)
                currentCandidates = [expanded]
                shouldAutocorrectCurrent = false
                renderSuggestionChips()
                return
            }
        }

        // 3. Tap suggestions with 2-word sentence-bounded context + optional inline CLDR emoji chip in slot 3
        let (prevWord, prev2Word) = extractPreviousTwoWords(from: before)
        let suppress = isSecureOrNoAutocorrectField()
        var buf = [CChar](repeating: 0, count: 512)
        let rc = prefix.withCString { pCStr in
            prevWord.withCString { prevCStr in
                prev2Word.withCString { prev2CStr in
                    kf_engine_suggest_tap_ctx(engine, pCStr, prevCStr, prev2CStr, suppress, &buf, buf.count)
                }
            }
        }
        if rc == KF_OK, let payload = decodeSuggestionJSON(buf) {
            var list = payload.candidates
            let emojiSource = !prefix.isEmpty ? prefix : prevWord
            if !isRawCodeMode, !emojiSource.isEmpty, let emoji = predictInlineEmoji(word: emojiSource) {
                if list.count >= 3 {
                    list[2] = emoji
                } else {
                    list.append(emoji)
                }
            }
            currentCandidates = list
            shouldAutocorrectCurrent = payload.should_autocorrect
            renderSuggestionChips()
        }
    }

    private func searchCLDREmojis(query: String, limit: Int) -> [EmojiMatchPayload] {
        var buf = [CChar](repeating: 0, count: 4096)
        let rc = query.withCString { qCStr in
            kf_utils_search_emojis(qCStr, limit, &buf, buf.count)
        }
        guard rc == KF_OK else { return [] }
        let str = decodeCString(buf)
        guard let data = str.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([EmojiMatchPayload].self, from: data)) ?? []
    }

    private func predictInlineEmoji(word: String) -> String? {
        var buf = [CChar](repeating: 0, count: 32)
        let rc = word.withCString { wCStr in
            kf_utils_predict_emoji(wCStr, &buf, buf.count)
        }
        return rc == KF_OK ? decodeCString(buf) : nil
    }

    private func renderSuggestionChips() {
        for (idx, btn) in suggestionButtons.enumerated() {
            let text = idx < currentCandidates.count ? currentCandidates[idx] : ""
            btn.setTitle(text, for: .normal)
            btn.isEnabled = !text.isEmpty
            let isPrimaryAutocorrect = (idx == 0 && shouldAutocorrectCurrent && !text.isEmpty)
            btn.backgroundColor = isPrimaryAutocorrect
                ? theme.accentBackground.withAlphaComponent(0.22)
                : theme.specialKeyBackground.withAlphaComponent(0.7)
            btn.titleLabel?.font = .systemFont(ofSize: 14, weight: isPrimaryAutocorrect ? .semibold : .medium)
            btn.setTitleColor(isPrimaryAutocorrect ? theme.accentBackground : theme.keyText, for: .normal)
        }
    }

    private func renderRestoreChip(word: String) {
        currentCandidates = ["Restore \"\(word)\""]
        shouldAutocorrectCurrent = false
        renderSuggestionChips()
    }

    private func handleSuggestionTap(index: Int) {
        retroRepairCandidate = nil
        if let recovery = pendingSwipeRecovery, index < recovery.alternatives.count {
            let chosen = recovery.alternatives[index]
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let prefixSpace = (!before.isEmpty && !before.hasSuffix(" ") && !before.hasSuffix("\n")) ? " " : ""
            textDocumentProxy.insertText(prefixSpace + chosen + " ")
            recordSwipeConfirmedIfPermitted(word: chosen, xs: recovery.xs, ys: recovery.ys)
            recordBigramIfPermitted(prev: recovery.prevWord, next: chosen)
            learnWordIfPermitted(chosen)
            pendingSwipeRecovery = nil
            refreshSuggestions()
            return
        }
        // Picking alternative #2/#3 right after a swipe replaces the swiped word and teaches the template.
        // Skip replacement when the tapped chip is an inline emoji prediction so it appends cleanly.
        if let swiped = lastSwipedInsert, index > 0, index < currentCandidates.count {
            let chosen = currentCandidates[index]
            let isEmojiChip = chosen.unicodeScalars.first.map { !$0.isASCII } ?? false
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            if !isEmojiChip, before.hasSuffix(swiped.word + " ") {
                for _ in (swiped.word + " ") {
                    textDocumentProxy.deleteBackward()
                }
                textDocumentProxy.insertText(chosen + " ")
                recordSwipeRejectedIfPermitted(word: swiped.word)
                recordSwipeConfirmedIfPermitted(word: chosen, xs: swiped.xs, ys: swiped.ys)
                recordBigramIfPermitted(prev: swiped.prevWord, next: chosen)
                learnWordIfPermitted(chosen)
                lastSwipedInsert = nil
                refreshSuggestions()
                return
            }
        }
        if let calc = pendingCalcResult, index == 0 {
            textDocumentProxy.insertText(" " + calc + " ")
            pendingCalcResult = nil
            refreshSuggestions()
            return
        }
        if let exp = pendingExpansion, index == 0 {
            for _ in exp.trigger {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText(exp.expansion + " ")
            pendingExpansion = nil
            refreshSuggestions()
            return
        }
        if let deleted = lastSwipeDeletedWord, index == 0 {
            textDocumentProxy.insertText(deleted + " ")
            lastSwipeDeletedWord = nil
            refreshSuggestions()
            return
        }
        guard index < currentCandidates.count else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let currentWord = extractCurrentWord(from: before)
        let chosen = applySmartCasing(currentCandidates[index], sourceTyped: currentWord.isEmpty ? nil : currentWord)
        for _ in currentWord {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(chosen + " ")
        didInsertAutoSpace = true
        if isShiftActive && !isCapsLock {
            isShiftActive = false
            updateKeyCapsOnly()
        }
        learnWordIfPermitted(chosen)
        refreshSuggestions()
    }

    @objc private func handleSuggestionLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let btn = gesture.view as? UIButton,
              btn.tag < currentCandidates.count,
              let engine = engineBox?.pointer else { return }
        let candidate = currentCandidates[btn.tag]
        let rawWord = extractCurrentWord(from: textDocumentProxy.documentContextBeforeInput ?? "")

        var actions: [(String, Bool, () -> Void)] = [
            ("Always Allow", false, {
                candidate.withCString { _ = kf_engine_personal_word_action(engine, $0, 1) }
            }),
            ("Forget Word", true, { [weak self] in
                candidate.withCString { _ = kf_engine_personal_word_action(engine, $0, 2) }
                self?.refreshSuggestions()
            })
        ]
        if !rawWord.isEmpty && rawWord.lowercased() != candidate.lowercased() {
            actions.append(("Never Replace", true, { [weak self] in
                rawWord.withCString { rCStr in
                    candidate.withCString { bCStr in
                        _ = kf_engine_ban_replacement(engine, rCStr, bCStr)
                    }
                }
                self?.refreshSuggestions()
            }))
        }
        presentInlineActionSheet(title: "Personal Dictionary: \"\(candidate)\"", actions: actions)
    }

    private func learnWordIfPermitted(_ word: String) {
        guard adaptiveLearningEnabled, !isSecureOrNoAutocorrectField(), let engine = engineBox?.pointer else { return }
        word.withCString { _ = kf_engine_personal_word_action(engine, $0, 0) }
    }

    private func recordBigramIfPermitted(prev: String, next: String) {
        guard adaptiveLearningEnabled, !isSecureOrNoAutocorrectField(),
              !prev.isEmpty, !next.isEmpty,
              let engine = engineBox?.pointer else { return }
        let now = UInt64(Date().timeIntervalSince1970)
        prev.withCString { pCStr in
            next.withCString { nCStr in
                _ = kf_engine_record_bigram(engine, pCStr, nCStr, now)
            }
        }
    }

    private func recordSwipeConfirmedIfPermitted(word: String, xs: [Float], ys: [Float]) {
        guard adaptiveLearningEnabled, !isSecureOrNoAutocorrectField(),
              xs.count >= 2, xs.count == ys.count,
              let engine = engineBox?.pointer else { return }
        let now = UInt64(Date().timeIntervalSince1970)
        word.withCString { wCStr in
            xs.withUnsafeBufferPointer { xPtr in
                ys.withUnsafeBufferPointer { yPtr in
                    _ = kf_engine_record_swipe_confirmed(engine, wCStr, xPtr.baseAddress, yPtr.baseAddress, xs.count, now)
                }
            }
        }
    }

    private func recordSwipeRejectedIfPermitted(word: String) {
        guard adaptiveLearningEnabled, !isSecureOrNoAutocorrectField(),
              let engine = engineBox?.pointer else { return }
        let now = UInt64(Date().timeIntervalSince1970)
        word.withCString { wCStr in
            _ = kf_engine_record_swipe_rejected(engine, wCStr, now)
        }
    }

    private func confirmPendingSwipeIfAny() {
        guard let swiped = lastSwipedInsert else { return }
        lastSwipedInsert = nil
        recordSwipeConfirmedIfPermitted(word: swiped.word, xs: swiped.xs, ys: swiped.ys)
        recordBigramIfPermitted(prev: swiped.prevWord, next: swiped.word)
        learnWordIfPermitted(swiped.word)
    }

    // MARK: - Helpers & Telemetry

    private func decodeCString(_ buf: [CChar]) -> String {
        let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func decodeSuggestionJSON(_ buf: [CChar]) -> SuggestionPayload? {
        let str = decodeCString(buf)
        guard let data = str.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SuggestionPayload.self, from: data)
    }

    private func extractCurrentWord(from before: String) -> String {
        let chars = before.reversed().prefix(while: { $0.isLetter || $0 == "'" || $0 == "-" || $0.isNumber || $0 == "_" || $0 == ":" || $0 == "." || $0 == "@" || $0 == "/" })
        return String(chars.reversed())
    }

    private func tryRetroactiveRepair(afterInsertingWord nextWord: String) {
        guard contextualGrammarEnabled, !isSecureOrNoAutocorrectField(),
              let cand = retroRepairCandidate,
              let engine = engineBox?.pointer else {
            retroRepairCandidate = nil
            return
        }
        retroRepairCandidate = nil

        let expectedTail = "\(cand.chosen) \(nextWord) "
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(expectedTail) else { return }

        var buf = [CChar](repeating: 0, count: 128)
        let rc = cand.prev2.withCString { p2 in
            cand.chosen.withCString { ch in
                cand.alt.withCString { al in
                    nextWord.withCString { nx in
                        kf_engine_check_retroactive_repair(engine, p2, ch, al, nx, &buf, buf.count)
                    }
                }
            }
        }
        if rc == KF_OK {
            let fixed = decodeCString(buf)
            if !fixed.isEmpty && fixed.lowercased() != cand.chosen.lowercased() {
                for _ in expectedTail {
                    textDocumentProxy.deleteBackward()
                }
                textDocumentProxy.insertText("\(fixed) \(nextWord) ")
                lastAutocorrect = (raw: "\(cand.chosen) \(nextWord)", replaced: "\(fixed) \(nextWord)")
                pushLocalUndo(.autocorrect(raw: "\(cand.chosen) \(nextWord)", replaced: "\(fixed) \(nextWord)"))
            }
        }
    }

    private func extractPreviousTwoWords(from before: String) -> (String, String) {
        // Stop strictly at the last sentence boundary so context never crosses sentences.
        let clause: Substring
        if let sepIdx = before.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" }) {
            clause = before[before.index(after: sepIdx)...]
        } else {
            clause = before[...]
        }
        let trimmed = clause.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if clause.hasSuffix(" ") {
            let p1 = parts.last ?? ""
            let p2 = parts.count >= 2 ? parts[parts.count - 2] : ""
            return (p1, p2)
        } else {
            let p1 = parts.count >= 2 ? parts[parts.count - 2] : ""
            let p2 = parts.count >= 3 ? parts[parts.count - 3] : ""
            return (p1, p2)
        }
    }

    private func extractPreviousWord(from before: String) -> String {
        extractPreviousTwoWords(from: before).0
    }

    private func updateStatusBanner() {
        let rssMB = Double(Self.currentPhysFootprintBytes()) / (1024.0 * 1024.0)
        let availMB = Double(os_proc_available_memory()) / (1024.0 * 1024.0)
        let accessState = hasFullAccess ? "FullAccess:ON" : "FullAccess:OFF"
        let modeState = isRawCodeMode ? "RawCode" : (engineBox != nil ? "Rust:OK" : "Rust:Deferred")
        statusLabel.text = String(format: "%@ | %@ | RSS:%.1fMB Avail:%.1fMB", accessState, modeState, rssMB, availMB)
    }

    private static func currentPhysFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        return kerr == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
