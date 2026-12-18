import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct GifItem: Sendable {
    let id: String
    let title: String
    let previewURL: URL
    let gifURL: URL
}

/// Zero-embedded-key GIF search client (user BYOK Giphy key in Keychain).
///
/// Enforces downsampled static `CGImage` thumbnails (`<= 120 px`) and a strict 4 MB
/// decoded RGBA byte budget so GIF browsing stays well under the 35 MB Jetsam target.
actor GifSearchClient {
    private let session: URLSession
    private var thumbnailCache: [String: (image: UIImage, bytes: Int)] = [:]
    private var totalCachedBytes: Int = 0
    private let maxCacheBytes: Int = 4 * 1024 * 1024
    private let maxGifBytes: Int = 4 * 1024 * 1024
    private(set) var lastErrorMessage: String?

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 10.0
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg)
    }

    func purgeCaches() {
        thumbnailCache.removeAll(keepingCapacity: false)
        totalCachedBytes = 0
    }

    func search(query: String, apiKey: String) async -> [GifItem] {
        await searchWithStatus(query: query, apiKey: apiKey).items
    }

    func searchWithStatus(query: String, apiKey: String) async -> (items: [GifItem], error: String?) {
        lastErrorMessage = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            let msg = "Missing Giphy API key."
            lastErrorMessage = msg
            return ([], msg)
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.giphy.com"
        components.path = "/v1/gifs/search"
        components.queryItems = [
            URLQueryItem(name: "api_key", value: trimmedKey),
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: "6"),
            URLQueryItem(name: "rating", value: "pg-13")
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            let msg = "Invalid Giphy search URL."
            lastErrorMessage = msg
            return ([], msg)
        }

        do {
            let (data, resp) = try await session.data(for: URLRequest(url: url))
            guard let http = resp as? HTTPURLResponse else {
                let msg = "Invalid response from Giphy."
                lastErrorMessage = msg
                return ([], msg)
            }
            if http.statusCode == 401 {
                let msg = "Invalid Giphy API key"
                lastErrorMessage = msg
                return ([], msg)
            }
            if http.statusCode == 429 {
                let msg = "Giphy rate limit reached, try again soon"
                lastErrorMessage = msg
                return ([], msg)
            }
            guard http.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = root["data"] as? [[String: Any]] else {
                let msg = "Giphy request failed (HTTP \(http.statusCode))."
                lastErrorMessage = msg
                return ([], msg)
            }

            var results: [GifItem] = []
            for item in items {
                guard let id = item["id"] as? String,
                      let images = item["images"] as? [String: Any],
                      let still = images["fixed_width_small_still"] as? [String: Any],
                      let stillStr = still["url"] as? String,
                      let stillURL = URL(string: stillStr),
                      stillURL.scheme?.lowercased() == "https",
                      let downsized = images["fixed_width_small"] as? [String: Any],
                      let gifStr = downsized["url"] as? String,
                      let gifURL = URL(string: gifStr),
                      gifURL.scheme?.lowercased() == "https" else {
                    continue
                }
                let title = (item["title"] as? String) ?? "GIF"
                results.append(GifItem(id: id, title: title, previewURL: stillURL, gifURL: gifURL))
            }
            return (results, nil)
        } catch {
            let msg = "Could not reach Giphy: \(error.localizedDescription)"
            lastErrorMessage = msg
            return ([], msg)
        }
    }

    /// Fetch and downsample a static thumbnail via `ImageIO` with strict RGBA byte budgeting.
    func loadDownsampledThumbnail(for item: GifItem) async -> UIImage? {
        if let cached = thumbnailCache[item.id] {
            return cached.image
        }
        guard item.previewURL.scheme?.lowercased() == "https",
              let (data, _) = try? await session.data(for: URLRequest(url: item.previewURL)),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 120
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let decodedBytes = cgImage.width * cgImage.height * 4
        let targetFloor = Int(Double(maxCacheBytes) * 0.9)
        while totalCachedBytes + decodedBytes > maxCacheBytes, let firstKey = thumbnailCache.keys.first {
            if let removed = thumbnailCache.removeValue(forKey: firstKey) {
                totalCachedBytes = max(0, totalCachedBytes - removed.bytes)
            }
            if totalCachedBytes <= targetFloor {
                break
            }
        }
        let image = UIImage(cgImage: cgImage)
        thumbnailCache[item.id] = (image: image, bytes: decodedBytes)
        totalCachedBytes += decodedBytes
        return image
    }

    func fetchRawGifData(for item: GifItem) async -> Data? {
        guard item.gifURL.scheme?.lowercased() == "https" else {
            return nil
        }
        do {
            let (bytes, resp) = try await session.bytes(for: URLRequest(url: item.gifURL))
            guard let http = resp as? HTTPURLResponse,
                  http.statusCode == 200 else {
                return nil
            }
            if http.expectedContentLength > Int64(maxGifBytes) {
                return nil
            }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(Int(http.expectedContentLength))
            }
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxGifBytes {
                    return nil
                }
            }
            return data
        } catch {
            return nil
        }
    }
}
