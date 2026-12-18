import Foundation

struct DictionarySource: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var urlString: String
    var enabled: Bool
    var wordCount: Int
    var isBuiltInPreset: Bool
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Pi-hole-style dynamic wordlist subscription manager and on-device KFD1 compiler.
///
/// Fetches enabled HTTPS plain-text wordlists (<= 5 MB each), merges them with the
/// bundled 45k-word `en_core.kfd1`, compiles a sorted binary `custom_merged.kfd1`,
/// and writes it to the shared App Group via atomic rename so live `mmap` instances stay safe.
@MainActor
final class DictionarySourceManager: ObservableObject {
    @Published var sources: [DictionarySource] = []
    @Published var isUpdating = false
    @Published var lastSummary = "Using built-in 45,000-word English dictionary."

    private let appGroupID = "group.com.joshuasutcliff.keyforge"
    private let maxDownloadBytes = 5 * 1024 * 1024
    private let maxMergedWords = 120_000

    init() {
        loadSources()
    }

    static var defaultPresets: [DictionarySource] {
        [
            DictionarySource(
                id: "preset-google-10k",
                name: "Google 10k US English (MIT)",
                urlString: "https://raw.githubusercontent.com/first20hours/google-10000-english/master/google-10000-english-usa.txt",
                enabled: false,
                wordCount: 0,
                isBuiltInPreset: true
            ),
            DictionarySource(
                id: "preset-tech-dev",
                name: "Tech, Rust, and Dev Jargon (Built-In Pack)",
                urlString: "local://tech-dev",
                enabled: true,
                wordCount: Self.techDevWords.count,
                isBuiltInPreset: true
            )
        ]
    }

    nonisolated private static let techDevWords: [(String, UInt16)] = [
        ("rust", 5000), ("cargo", 4800), ("clippy", 4600), ("swiftui", 4800), ("uikit", 4700),
        ("xcode", 4900), ("xcodebuild", 4500), ("xcframework", 4400), ("uniffi", 4300),
        ("sqlite", 4800), ("mmap", 4600), ("jetsam", 4200), ("sigmamini", 4500),
        ("tailscale", 4700), ("proxmox", 4600), ("docker", 4800), ("kubernetes", 4500),
        ("pihole", 4600), ("github", 4900), ("obsidian", 4800), ("markdown", 4700),
        ("jsonl", 4400), ("toml", 4500), ("yaml", 4600), ("webhook", 4500),
        ("openai", 4700), ("anthropic", 4700), ("claude", 4800), ("gemini", 4800),
        ("ollama", 4600), ("vllm", 4300), ("async", 4700), ("await", 4700),
        ("mutex", 4400), ("struct", 4600), ("enum", 4600), ("impl", 4500),
        ("refactor", 4500), ("benchmark", 4500), ("latency", 4500), ("telemetry", 4400),
        ("keychain", 4600), ("sandbox", 4500), ("entitlements", 4300), ("testflight", 4600)
    ]

    private func sourcesFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dictionary-sources.json")
    }

    func loadSources() {
        if let url = sourcesFileURL(),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([DictionarySource].self, from: data),
           !decoded.isEmpty {
            sources = decoded
        } else {
            sources = Self.defaultPresets
        }
    }

    func saveSources() {
        guard let url = sourcesFileURL() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(sources) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    nonisolated static func isAllowedRemoteHTTPSURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" ||
            host.hasSuffix(".localhost") ||
            host == "::1" ||
            host.hasPrefix("127.") ||
            host.hasPrefix("10.") ||
            host.hasPrefix("192.168.") ||
            host.hasPrefix("169.254.") {
            return false
        }
        return true
    }

    func addCustomURL(name: String, urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed), parsed.scheme?.lowercased() == "https" else {
            return "Only HTTPS wordlist URLs are allowed."
        }
        guard Self.isAllowedRemoteHTTPSURL(parsed) else {
            return "Local or private network URLs are not allowed."
        }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = DictionarySource(
            id: UUID().uuidString,
            name: label.isEmpty ? (parsed.host ?? "Custom List") : label,
            urlString: trimmed,
            enabled: true,
            wordCount: 0,
            isBuiltInPreset: false
        )
        sources.append(entry)
        saveSources()
        return nil
    }

    func toggleSource(id: String) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[idx].enabled.toggle()
        saveSources()
    }

    func removeSources(at offsets: IndexSet) {
        sources.remove(atOffsets: offsets)
        saveSources()
    }

    /// Import a local plain-text `.txt` wordlist file and compile it off the main actor.
    func importLocalWordlist(text: String, name: String) {
        isUpdating = true
        lastSummary = "Importing \(name)..."
        let appGroupID = self.appGroupID
        let maxMergedWords = self.maxMergedWords

        Task { [weak self] in
            let (parsedCount, mergedCount, wroteOK) = await Task.detached(priority: .userInitiated) {
                let parsed = Self.parseWordlistText(text, defaultFreq: 3200)
                var merged = Self.readBaseBundledKfd1Words()
                for (w, f) in parsed {
                    merged[w] = max(merged[w] ?? 0, f)
                }
                let ok = Self.compileAndWriteMergedKfd1(
                    words: merged,
                    appGroupID: appGroupID,
                    maxMergedWords: maxMergedWords
                )
                return (parsed.count, merged.count, ok)
            }.value

            guard let self else { return }
            self.isUpdating = false
            if wroteOK {
                self.lastSummary = "Imported \(parsedCount) words from \(name). Merged pack: \(mergedCount) words."
            } else {
                self.lastSummary = "Failed to write merged dictionary to App Group."
            }
        }
    }

    /// Fetch all enabled HTTPS sources, merge with bundled base dictionary, and compile `custom_merged.kfd1`.
    func updateAndCompileAll() async {
        isUpdating = true
        defer { isUpdating = false }

        let snapshotSources = sources
        let appGroupID = self.appGroupID
        let maxDownloadBytes = self.maxDownloadBytes
        let maxMergedWords = self.maxMergedWords

        let result = await Task.detached(priority: .userInitiated) {
            var merged = Self.readBaseBundledKfd1Words()
            let baseCount = merged.count

            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 12.0
            cfg.timeoutIntervalForResource = 25.0
            let delegate = NoRedirectDelegate()
            let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            var updatedCounts: [String: Int] = [:]
            var addedTotal = 0

            for source in snapshotSources {
                guard source.enabled else { continue }
                let urlStr = source.urlString
                if urlStr == "local://tech-dev" {
                    for (w, f) in Self.techDevWords {
                        merged[w] = max(merged[w] ?? 0, f)
                    }
                    updatedCounts[source.id] = Self.techDevWords.count
                    addedTotal += Self.techDevWords.count
                    continue
                }
                guard let url = URL(string: urlStr),
                      Self.isAllowedRemoteHTTPSURL(url),
                      let text = await Self.fetchWordlistText(from: url, session: session, maxBytes: maxDownloadBytes) else {
                    continue
                }
                let parsed = Self.parseWordlistText(text, defaultFreq: 2500)
                updatedCounts[source.id] = parsed.count
                addedTotal += parsed.count
                for (w, f) in parsed {
                    merged[w] = max(merged[w] ?? 0, f)
                }
            }

            let wroteOK = Self.compileAndWriteMergedKfd1(
                words: merged,
                appGroupID: appGroupID,
                maxMergedWords: maxMergedWords
            )
            return (updatedCounts, baseCount, addedTotal, merged.count, wroteOK)
        }.value

        for idx in sources.indices {
            if let count = result.0[sources[idx].id] {
                sources[idx].wordCount = count
            }
        }
        saveSources()
        if result.4 {
            lastSummary = "Compiled \(result.3) words (base \(result.1) + \(result.2) from enabled lists)."
        } else {
            lastSummary = "App Group unavailable; could not write custom_merged.kfd1."
        }
    }

    func resetToBuiltInDictionary() {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            let dest = container.appendingPathComponent("Snapshots/custom_merged.kfd1")
            try? FileManager.default.removeItem(at: dest)
        }
        lastSummary = "Reset to built-in 45,000-word English dictionary."
    }

    // MARK: - KFD1 Binary Parser & Compiler

    nonisolated private static func fetchWordlistText(from url: URL, session: URLSession, maxBytes: Int) async -> String? {
        do {
            let (bytes, resp) = try await session.bytes(for: URLRequest(url: url))
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               contentType.contains("text/html") {
                return nil
            }
            if http.expectedContentLength > Int64(maxBytes) {
                return nil
            }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(Int(http.expectedContentLength))
            }
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    return nil
                }
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
            let trimmedStart = text.trimmingCharacters(in: trimSet).lowercased()
            if trimmedStart.hasPrefix("<!doctype") || trimmedStart.hasPrefix("<html") {
                return nil
            }
            return text
        } catch {
            return nil
        }
    }

    nonisolated static func parseWordlistText(_ text: String, defaultFreq: UInt16) -> [(String, UInt16)] {
        var result: [(String, UInt16)] = []
        let lines = text.split(whereSeparator: \.isNewline)
        let total = max(1, lines.count)
        for (lineIdx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
                continue
            }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," })
            guard let first = parts.first else { continue }
            let word = first.lowercased()
            guard word.count >= 2, word.count <= 24,
                  word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) else {
                continue
            }
            let freq: UInt16
            if parts.count >= 2, let explicit = UInt32(parts[1]) {
                freq = UInt16(min(explicit, 65000))
            } else {
                // Rank earlier lines slightly higher (supports frequency-ordered lists like Google 10k).
                let rankRatio = Double(total - lineIdx) / Double(total)
                freq = UInt16(max(400, Int(Double(defaultFreq) * (0.4 + 0.6 * rankRatio))))
            }
            result.append((word, freq))
        }
        return result
    }

    nonisolated private static func readBaseBundledKfd1Words() -> [String: UInt16] {
        guard let url = Bundle.main.url(forResource: "en_core", withExtension: "kfd1"),
              let data = try? Data(contentsOf: url),
              data.count >= 16 else {
            return [:]
        }
        var dict: [String: UInt16] = [:]
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian })
        let poolStart = 16 + count * 4
        guard poolStart <= data.count else { return [:] }
        dict.reserveCapacity(count)

        for i in 0..<count {
            let offPos = 16 + i * 4
            let relOff = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offPos, as: UInt32.self).littleEndian })
            let recPos = poolStart + relOff
            guard recPos + 3 <= data.count else { break }
            let freq = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: recPos, as: UInt16.self).littleEndian }
            let wordLen = Int(data[recPos + 2])
            let wordStart = recPos + 3
            let wordEnd = wordStart + wordLen
            guard wordEnd <= data.count else { break }
            if let word = String(data: data[wordStart..<wordEnd], encoding: .utf8) {
                dict[word] = freq
            }
        }
        return dict
    }

    nonisolated private static func compileAndWriteMergedKfd1(
        words: [String: UInt16],
        appGroupID: String,
        maxMergedWords: Int
    ) -> Bool {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return false
        }
        let dir = container.appendingPathComponent("Snapshots", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let capped: [(String, UInt16)]
            if words.count > maxMergedWords {
                capped = words
                    .sorted { $0.value > $1.value }
                    .prefix(maxMergedWords)
                    .sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            } else {
                capped = words.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            }

            var offsets: [UInt32] = []
            offsets.reserveCapacity(capped.count)
            var pool = Data()
            pool.reserveCapacity(capped.count * 12)

            for (w, freq) in capped {
                let wb = Data(w.utf8)
                guard wb.count <= 255 else { continue }
                offsets.append(UInt32(pool.count))
                var leFreq = freq.littleEndian
                withUnsafeBytes(of: &leFreq) { pool.append(contentsOf: $0) }
                pool.append(UInt8(wb.count))
                pool.append(wb)
            }

            let entryCount = UInt32(offsets.count)
            let offsetBytes = entryCount * 4
            let payloadBytes = offsetBytes + UInt32(pool.count)

            var out = Data(capacity: 16 + Int(payloadBytes))
            out.append(contentsOf: [0x4B, 0x46, 0x44, 0x31]) // "KFD1"
            var ver: UInt16 = 1
            var flags: UInt16 = 0
            var leCount = entryCount.littleEndian
            var lePayload = payloadBytes.littleEndian
            withUnsafeBytes(of: &ver) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &flags) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &leCount) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &lePayload) { out.append(contentsOf: $0) }
            for off in offsets {
                var leOff = off.littleEndian
                withUnsafeBytes(of: &leOff) { out.append(contentsOf: $0) }
            }
            out.append(pool)

            let dest = dir.appendingPathComponent("custom_merged.kfd1")
            try out.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }
}
