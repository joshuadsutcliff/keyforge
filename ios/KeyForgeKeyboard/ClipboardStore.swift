import Foundation
import KeyForgeFFI

struct CapturedClip: Codable, Identifiable {
    let id: String
    let text: String
    let capturedAtEpoch: UInt64
    var pinned: Bool
    let expiresAtEpoch: UInt64?
}

/// Extension-private explicit-capture clipboard history store.
///
/// Enforces 120-second OTP expiry on every access and extension resume,
/// and protects the file with CompleteUntilFirstUserAuthentication.
@MainActor
final class ClipboardStore {
    private static let otpTTLSeconds: UInt64 = 120
    private static let maxClips = 30

    private let fileURL: URL
    private(set) var clips: [CapturedClip] = []

    init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appendingPathComponent("clipboard-history.json")
        loadAndPrune()
    }

    func loadAndPrune() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([CapturedClip].self, from: data) {
            clips = decoded
        }
        pruneExpired()
    }

    func pruneExpired() {
        let now = UInt64(Date().timeIntervalSince1970)
        let beforeCount = clips.count
        clips.removeAll { clip in
            if clip.pinned { return false }
            if let exp = clip.expiresAtEpoch {
                return now >= exp
            }
            return false
        }
        if clips.count != beforeCount {
            persist()
        }
    }

    func capture(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pruneExpired()

        // Deduplicate against top non-pinned clip
        if let existingIdx = clips.firstIndex(where: { $0.text == text }) {
            let existing = clips.remove(at: existingIdx)
            clips.insert(existing, at: 0)
            persist()
            return
        }

        let now = UInt64(Date().timeIntervalSince1970)
        let isOTP = text.withCString { kf_utils_is_likely_otp($0) }
        let clip = CapturedClip(
            id: UUID().uuidString,
            text: text,
            capturedAtEpoch: now,
            pinned: false,
            expiresAtEpoch: isOTP ? now + Self.otpTTLSeconds : nil
        )
        clips.insert(clip, at: 0)
        trimToBudget()
        persist()
    }

    func togglePin(id: String) {
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[idx].pinned.toggle()
        clips.sort { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            return lhs.capturedAtEpoch > rhs.capturedAtEpoch
        }
        persist()
    }

    func delete(id: String) {
        clips.removeAll { $0.id == id }
        persist()
    }

    private func trimToBudget() {
        while clips.count > Self.maxClips {
            if let lastUnpinned = clips.lastIndex(where: { !$0.pinned }) {
                clips.remove(at: lastUnpinned)
            } else {
                break
            }
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(clips) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
