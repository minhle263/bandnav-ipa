import Foundation
import CoreLocation
import MapKit

enum LinkParserError: LocalizedError {
    case emptyInput
    case locationNotFound

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Vui lòng nhập địa chỉ hoặc dán link Google Maps."
        case .locationNotFound:
            return "Không tách được tọa độ từ link Google Maps này. Hãy thử mở link trong Safari rồi copy link dài, hoặc gõ tên địa điểm."
        }
    }
}

enum GoogleMapsLinkParser {
    static func parse(_ rawInput: String, near userLocation: CLLocationCoordinate2D?) async throws -> (name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LinkParserError.emptyInput
        }

        // 1. Direct "lat, lng" input
        if let directCoord = extractCoordinates(
            from: trimmed,
            pattern: #"^\s*(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)\s*$"#
        ) {
            return (name: "Điểm đã chọn", coordinate: directCoord)
        }

        // 2. URL input (including maps.app.goo.gl / goo.gl/maps short links)
        if let extractedURL = extractFirstURL(from: trimmed) {
            let expanded = await resolveRedirects(for: extractedURL)
            if let parsed = parseGoogleMapsURLString(expanded.urlString, fallbackHTML: expanded.htmlSnippet) {
                return parsed
            }
            if let parsed = parseGoogleMapsURLString(extractedURL.absoluteString, fallbackHTML: nil) {
                return parsed
            }

            // Never pass a raw http(s) URL to MKLocalSearch (which triggers MKErrorDomain 4).
            // Only fall back to MKLocalSearch if we extracted a clean human-readable place name.
            if let candidateName = extractBestPlaceName(
                rawInput: trimmed,
                expandedURL: expanded.urlString,
                html: expanded.htmlSnippet
            ) {
                return try await searchAddress(candidateName, near: userLocation)
            }

            throw LinkParserError.locationNotFound
        }

        // 3. Plain text address search via MKLocalSearch
        return try await searchAddress(trimmed, near: userLocation)
    }

    private static func extractFirstURL(from text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return URL(string: text)
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if let match = detector.firstMatch(in: text, options: [], range: range), let url = match.url {
            return url
        }
        return nil
    }

    private static func resolveRedirects(for url: URL) async -> (urlString: String, htmlSnippet: String?) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            var finalURL = response.url?.absoluteString ?? url.absoluteString
            if let continueTarget = extractQueryParam(named: "continue", from: finalURL) {
                finalURL = continueTarget
            }
            let html = String(data: data, encoding: .utf8)
            return (finalURL, html)
        } catch {
            return (url.absoluteString, nil)
        }
    }

    private static func parseGoogleMapsURLString(_ urlString: String, fallbackHTML: String?) -> (name: String, coordinate: CLLocationCoordinate2D)? {
        let placeName = extractPlaceName(from: urlString)
            ?? extractPlaceNameFromQuery(urlString)
            ?? extractMetaTitle(from: fallbackHTML)
            ?? "Điểm đến Google Maps"

        let urlPatterns = [
            #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#,
            #"@(-?\d+\.\d+),(-?\d+\.\d+)"#,
            #"[?&](?:q|query|ll|destination|center)=(-?\d+\.\d+)(?:%2C|,)(-?\d+\.\d+)"#
        ]

        for pattern in urlPatterns {
            if let coord = extractCoordinates(from: urlString, pattern: pattern) {
                return (placeName, coord)
            }
        }

        if let html = fallbackHTML {
            let htmlPatterns = [
                #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#,
                #"center=(-?\d+\.\d+)(?:%2C|,)(-?\d+\.\d+)"#,
                #"markers=[^"&]*?(-?\d+\.\d+)(?:%2C|,)(-?\d+\.\d+)"#,
                #"\[null,null,(-?\d+\.\d+),(-?\d+\.\d+)\]"#,
                #"@(-?\d+\.\d+),(-?\d+\.\d+)"#
            ]
            for pattern in htmlPatterns {
                if let coord = extractCoordinates(from: html, pattern: pattern) {
                    let htmlName = extractPlaceName(from: html) ?? placeName
                    return (htmlName, coord)
                }
            }
        }

        return nil
    }

    private static func extractBestPlaceName(rawInput: String, expandedURL: String, html: String?) -> String? {
        if let name = extractPlaceName(from: expandedURL), !looksLikeURL(name) {
            return name
        }
        if let name = extractPlaceNameFromQuery(expandedURL), !looksLikeURL(name) {
            return name
        }
        if let name = extractMetaTitle(from: html), !looksLikeURL(name), name.lowercased() != "google maps" {
            return name
        }

        // Handle multi-line shared text like "Trung tâm thiết kế DAS\nhttps://maps.app.goo.gl/..."
        let lines = rawInput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !looksLikeURL($0) }
        return lines.first
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("http://") || lower.contains("https://") || lower.contains("goo.gl/")
    }

    private static func extractPlaceName(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"/maps/place/([^/?&]+)"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let nameRange = Range(match.range(at: 1), in: text) else {
            return nil
        }

        let rawName = String(text[nameRange]).replacingOccurrences(of: "+", with: " ")
        let decoded = rawName.removingPercentEncoding ?? rawName
        let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func extractPlaceNameFromQuery(_ urlString: String) -> String? {
        guard let qValue = extractQueryParam(named: "q", from: urlString) else { return nil }
        // Ignore if q is pure coordinates
        if extractCoordinates(from: qValue, pattern: #"^\s*(-?\d+\.\d+)\s*,\s*(-?\d+\.\d+)\s*$"#) != nil {
            return nil
        }
        let cleaned = qValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func extractQueryParam(named name: String, from urlString: String) -> String? {
        guard let components = URLComponents(string: urlString),
              let value = components.queryItems?.first(where: { $0.name == name })?.value else {
            return nil
        }
        return value.replacingOccurrences(of: "+", with: " ")
    }

    private static func extractMetaTitle(from html: String?) -> String? {
        guard let html else { return nil }
        let patterns = [
            #"<meta[^>]+(?:property|name)=["']og:title["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:title["']"#,
            #"<meta[^>]+itemprop=["']name["'][^>]+content=["']([^"']+)["']"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            if let match = regex.firstMatch(in: html, options: [], range: range),
               match.numberOfRanges >= 2,
               let contentRange = Range(match.range(at: 1), in: html) {
                var title = String(html[contentRange])
                title = title
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&#39;", with: "'")
                    .replacingOccurrences(of: "&#x27;", with: "'")
                    .replacingOccurrences(of: "&quot;", with: "\"")
                for suffix in [" - Google Maps", " · Google Maps", " - Google Tìm kiếm"] {
                    if title.hasSuffix(suffix) {
                        title = String(title.dropLast(suffix.count))
                    }
                }
                let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        return nil
    }

    private static func extractCoordinates(from text: String, pattern: String) -> CLLocationCoordinate2D? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 3,
              let latRange = Range(match.range(at: 1), in: text),
              let lngRange = Range(match.range(at: 2), in: text),
              let lat = Double(text[latRange]),
              let lng = Double(text[lngRange]),
              (-90...90).contains(lat),
              (-180...180).contains(lng) else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    private static func searchAddress(_ query: String, near userLocation: CLLocationCoordinate2D?) async throws -> (name: String, coordinate: CLLocationCoordinate2D) {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let userLocation {
            request.region = MKCoordinateRegion(
                center: userLocation,
                span: MKCoordinateSpan(latitudeDelta: 0.25, longitudeDelta: 0.25)
            )
        } else {
            request.region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 10.7769, longitude: 106.7009),
                span: MKCoordinateSpan(latitudeDelta: 6.0, longitudeDelta: 6.0)
            )
        }

        let search = MKLocalSearch(request: request)
        let response = try await search.start()
        guard let firstItem = response.mapItems.first else {
            throw LinkParserError.locationNotFound
        }
        let name = firstItem.name ?? query
        return (name: name, coordinate: firstItem.placemark.coordinate)
    }
}
