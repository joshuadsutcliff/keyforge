import Foundation

struct ReferenceCard: Sendable {
    let title: String
    let summary: String
    let urlString: String
}

/// Zero-key native Swift URLSession client for Wikipedia MediaWiki prefixsearch + extracts cards.
///
/// Never launches Safari (Guideline 4.4.1 compliant); results insert directly as text.
actor ReferenceSearchClient {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5.0
        cfg.timeoutIntervalForResource = 7.0
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg)
    }

    func search(query: String) async -> [ReferenceCard] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return []
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "en.wikipedia.org"
        components.path = "/w/api.php"
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "prefixsearch"),
            URLQueryItem(name: "gpssearch", value: trimmed),
            URLQueryItem(name: "gpslimit", value: "4"),
            URLQueryItem(name: "prop", value: "extracts|info"),
            URLQueryItem(name: "inprop", value: "url"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exsentences", value: "2"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2")
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            return []
        }

        var req = URLRequest(url: url)
        req.setValue("KeyForge-iOS/0.1 (https://joshuasutcliff.com)", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = root["query"] as? [String: Any],
              let pages = queryObj["pages"] as? [[String: Any]] else {
            return []
        }

        let sortedPages = pages.sorted {
            ($0["index"] as? Int ?? Int.max) < ($1["index"] as? Int ?? Int.max)
        }

        var cards: [ReferenceCard] = []
        for page in sortedPages {
            guard let title = page["title"] as? String, !title.isEmpty,
                  let fullURL = page["fullurl"] as? String, !fullURL.isEmpty else {
                continue
            }
            let rawExtract = (page["extract"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let summary = rawExtract.isEmpty ? title : rawExtract
            cards.append(ReferenceCard(title: title, summary: summary, urlString: fullURL))
        }
        return cards
    }
}
