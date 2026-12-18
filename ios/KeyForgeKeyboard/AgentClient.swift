import Foundation
import KeyForgeFFI

struct AgentConfig: Codable, Sendable {
    var enabled: Bool = false
    var consentAccepted: Bool = false
    var provider: String = "openai" // openai | anthropic | gemini | openrouter | custom_https
    var baseURL: String = "https://api.openai.com/v1/chat/completions"
    var fastModel: String = "gpt-4o-mini"
    var deepModel: String = "gpt-4o"
    var webhookURL: String = ""
}

enum AgentError: LocalizedError {
    case disabledOrNoConsent
    case insecureScheme
    case missingAPIKey
    case invalidEndpoint
    case httpFailure(Int)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .disabledOrNoConsent: return "Enable AI and accept provider consent in KeyForge Settings."
        case .insecureScheme: return "HTTPS is required (use tailscale serve or TLS for self-hosted servers)."
        case .missingAPIKey: return "Add your API key in KeyForge Settings (stored in iOS Keychain)."
        case .invalidEndpoint: return "Invalid HTTPS endpoint URL."
        case .httpFailure(let code): return "Endpoint returned HTTP \(code)."
        case .emptyResponse: return "Endpoint returned an empty response."
        }
    }
}

private final class AgentNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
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

/// Native Swift URLSession client for optional off-by-default BYOK AI transforms
/// and slash-command remote MCP / HTTPS webhook calls.
///
/// Enforces:
/// - Strict HTTPS-only endpoints (zero plain HTTP ATS exceptions)
/// - Explicit trigger + user consent (zero passive keystroke streaming)
/// - Local OTP/secret check before dispatch
actor AgentClient {
    private let session: URLSession
    private let redirectDelegate = AgentNoRedirectDelegate()

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15.0
        cfg.timeoutIntervalForResource = 25.0
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg, delegate: redirectDelegate, delegateQueue: nil)
    }

    static func isValidHTTPSURL(_ urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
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

    static func containsSensitivePattern(_ text: String) -> Bool {
        if text.withCString({ kf_utils_is_likely_otp($0) }) {
            return true
        }
        if text.contains("eyJ") || text.contains("AKIA") {
            return true
        }
        let lower = text.lowercased()
        let markers = [
            "sk-",
            "sk-ant-",
            "rk_live_",
            "sk_live_",
            "ghp_",
            "bearer ",
            "-----begin ",
            "password="
        ]
        if markers.contains(where: { lower.contains($0) }) {
            return true
        }
        if text.range(of: #"\b(?:\d{4}[ -]?){3}\d{4}\b"#, options: .regularExpression) != nil {
            return true
        }
        if text.range(of: #"\b(?:code|otp|pin)\b(?:\s+is)?[\s:=-]*\d{6}\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    func runTransform(
        instruction: String,
        contextText: String,
        useDeepModel: Bool,
        config: AgentConfig,
        apiKey: String
    ) async throws -> String {
        guard config.enabled && config.consentAccepted else {
            throw AgentError.disabledOrNoConsent
        }
        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedBase), url.scheme?.lowercased() == "https" else {
            throw AgentError.insecureScheme
        }
        guard Self.isValidHTTPSURL(trimmedBase) else {
            throw AgentError.invalidEndpoint
        }
        if config.provider != "custom_https" && apiKey.isEmpty {
            throw AgentError.missingAPIKey
        }

        let model = useDeepModel ? config.deepModel : config.fastModel
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            if config.provider == "anthropic" {
                req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        }

        let prompt = "\(instruction)\n\nText:\n\(contextText)\n\nReturn only the final text with no preamble."
        let body: [String: Any]
        if config.provider == "anthropic" {
            body = [
                "model": model,
                "max_tokens": 512,
                "messages": [["role": "user", "content": prompt]]
            ]
        } else {
            body = [
                "model": model,
                "messages": [
                    ["role": "system", "content": "Return only the transformed text cleanly and concisely."],
                    ["role": "user", "content": prompt]
                ]
            ]
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw AgentError.invalidEndpoint
        }
        guard (200...299).contains(http.statusCode) else {
            throw AgentError.httpFailure(http.statusCode)
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // OpenAI / OpenRouter / Ollama-compatible response
            if let choices = json["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any],
               let content = msg["content"] as? String,
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // Anthropic response
            if let contentArr = json["content"] as? [[String: Any]],
               let text = contentArr.first?["text"] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        throw AgentError.emptyResponse
    }

    /// Invoke a user-configured remote MCP / HTTPS webhook for slash commands (`/cal`, `/note`, `/ask`).
    func runSlashWebhook(command: String, argument: String, config: AgentConfig, token: String) async throws -> String {
        guard config.enabled && config.consentAccepted else {
            throw AgentError.disabledOrNoConsent
        }
        let trimmedWebhook = config.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedWebhook), url.scheme?.lowercased() == "https" else {
            throw AgentError.insecureScheme
        }
        guard Self.isValidHTTPSURL(trimmedWebhook) else {
            throw AgentError.invalidEndpoint
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = ["command": command, "argument": argument]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw AgentError.invalidEndpoint
        }
        guard (200...299).contains(http.statusCode) else {
            throw AgentError.httpFailure(http.statusCode)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let result = (json["text"] as? String) ?? (json["result"] as? String) {
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        throw AgentError.emptyResponse
    }
}
