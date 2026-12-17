import Foundation
import CoreLocation
import MapKit

enum LinkParserError: LocalizedError {
    case emptyInput
    case locationNotFound(detail: String?)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Vui lòng nhập địa chỉ hoặc dán link Google Maps."
        case .locationNotFound(let detail):
            if let detail, !detail.isEmpty {
                return "Không tách được tọa độ (\(detail)). Hãy chạm giữ lên bản đồ để ghim điểm, hoặc gõ tên đường."
            }
            return "Không tách được tọa độ từ link hoặc địa chỉ này. Hãy chạm giữ lên bản đồ để ghim điểm, hoặc gõ tên đường rõ hơn."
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
            let resolved = await resolveRedirects(for: extractedURL)

            // Scan every captured URL hop (raw + percent-decoded) before touching HTML
            for candidateURL in resolved.urls {
                if let parsed = parseGoogleMapsURLString(candidateURL, fallbackHTML: nil) {
                    return parsed
                }
                if let decoded = candidateURL.removingPercentEncoding,
                   decoded != candidateURL,
                   let parsed = parseGoogleMapsURLString(decoded, fallbackHTML: nil) {
                    return parsed
                }
            }

            // Scan final HTML body as well
            if let html = resolved.htmlSnippet,
               let parsed = parseGoogleMapsURLString(resolved.urls.last ?? extractedURL.absoluteString, fallbackHTML: html) {
                return parsed
            }

            // Never pass a raw http(s) URL to MKLocalSearch (which throws MKErrorDomain 4).
            // Instead, geocode extracted clean place/address candidates via MKLocalSearch, then Nominatim.
            let candidates = extractCandidateQueries(
                rawInput: trimmed,
                urls: resolved.urls,
                html: resolved.htmlSnippet
            )
            for candidate in candidates {
                if let found = try? await searchAddress(candidate, near: userLocation) {
                    return found
                }
                if let nominatimFound = await searchNominatim(query: candidate) {
                    return nominatimFound
                }
            }

            let finalHost = URL(string: resolved.urls.last ?? "")?.host ?? extractedURL.host ?? "unknown"
            let titleDiag = candidates.first.map { ", title: \($0.prefix(28))" } ?? ""
            throw LinkParserError.locationNotFound(detail: "host: \(finalHost)\(titleDiag)")
        }

        // 3. Plain text address search: try MKLocalSearch, then Nominatim fallback
        if let found = try? await searchAddress(trimmed, near: userLocation) {
            return found
        }
        if let nominatimFound = await searchNominatim(query: trimmed) {
            return nominatimFound
        }
        throw LinkParserError.locationNotFound(detail: nil)
    }

    // MARK: - Redirect Chain Capture

    private final class RedirectCaptureDelegate: NSObject, URLSessionTaskDelegate {
        private let lock = NSLock()
        private var urls: [String] = []

        func record(_ urlString: String) {
            lock.lock()
            if !urls.contains(urlString) {
                urls.append(urlString)
            }
            lock.unlock()
        }

        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if let location = response.value(forHTTPHeaderField: "Location") {
                record(location)
            }
            guard let nextURL = request.url else {
                completionHandler(nil)
                return
            }

            let nextString = nextURL.absoluteString
            record(nextString)

            if let continueParam = extractQueryParam(named: "continue", from: nextString) {
                record(continueParam)
            }

            let host = nextURL.host?.lowercased() ?? ""
            let alreadyHasMaps = snapshot().contains {
                let lower = $0.lowercased()
                return lower.contains("google.com/maps") || lower.contains("!3d") || lower.contains("@")
            }

            if (host.contains("consent.google.") || host.contains("accounts.google.")) && alreadyHasMaps {
                completionHandler(nil)
                return
            }

            if snapshot().count >= 8 {
                completionHandler(nil)
                return
            }

            var forwarded = request
            forwarded.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
            forwarded.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            completionHandler(forwarded)
        }
    }

    private static func resolveRedirects(for url: URL) async -> (urls: [String], htmlSnippet: String?) {
        let delegate = RedirectCaptureDelegate()
        delegate.record(url.absoluteString)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await session.data(for: request)
            if let finalURL = response.url?.absoluteString {
                delegate.record(finalURL)
                if let continueTarget = extractQueryParam(named: "continue", from: finalURL) {
                    delegate.record(continueTarget)
                }
            }
            let html = String(data: data, encoding: .utf8)
            return (delegate.snapshot(), html)
        } catch {
            return (delegate.snapshot(), nil)
        }
    }

    // MARK: - Coordinate & Place Name Extraction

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

    private static func parseGoogleMapsURLString(_ urlString: String, fallbackHTML: String?) -> (name: String, coordinate: CLLocationCoordinate2D)? {
        let placeName = extractPlaceName(from: urlString)
            ?? extractPlaceNameFromQuery(urlString)
            ?? extractMetaContent(from: fallbackHTML).first
            ?? "Điểm đến Google Maps"

        let urlPatterns = [
            #"(?:!|%21)3d(-?\d+\.\d+)(?:!|%21)4d(-?\d+\.\d+)"#,
            #"(?:@|%40)(-?\d+\.\d+)(?:%252c|%2c|,)(-?\d+\.\d+)"#,
            #"[?&](?:q|query|ll|destination|center|sll)=(-?\d+\.\d+)(?:%252c|%2c|,)(-?\d+\.\d+)"#
        ]

        for pattern in urlPatterns {
            if let coord = extractCoordinates(from: urlString, pattern: pattern) {
                return (placeName, coord)
            }
        }

        if let html = fallbackHTML {
            let htmlPatterns = [
                #"(?:!|%21)3d(-?\d+\.\d+)(?:!|%21)4d(-?\d+\.\d+)"#,
                #"center=(-?\d+\.\d+)(?:%252c|%2c|,)(-?\d+\.\d+)"#,
                #"markers=[^"&]*?(-?\d+\.\d+)(?:%252c|%2c|,)(-?\d+\.\d+)"#,
                #"\[null,null,(-?\d+\.\d+),(-?\d+\.\d+)\]"#,
                #"(?:@|%40)(-?\d+\.\d+)(?:%252c|%2c|,)(-?\d+\.\d+)"#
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

    private static func extractCandidateQueries(rawInput: String, urls: [String], html: String?) -> [String] {
        var candidates: [String] = []

        func appendCandidate(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !looksLikeURL(trimmed),
                  trimmed.lowercased() != "google maps",
                  trimmed.lowercased() != "before you continue to google maps" else {
                return
            }
            // If formatted as "Place Name · Street Address", try street address first, then full text
            if trimmed.contains(" · ") {
                let parts = trimmed.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let addressPart = parts.last, !addressPart.isEmpty, !candidates.contains(addressPart) {
                    candidates.append(addressPart)
                }
            }
            if !candidates.contains(trimmed) {
                candidates.append(trimmed)
            }
        }

        for url in urls {
            appendCandidate(extractPlaceName(from: url))
            appendCandidate(extractPlaceNameFromQuery(url))
        }

        for metaText in extractMetaContent(from: html) {
            appendCandidate(metaText)
        }

        // Check non-URL lines in multi-line shared text (e.g., "Tên địa điểm\nhttps://maps.app.goo.gl/...")
        let lines = rawInput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for line in lines {
            appendCandidate(line)
        }

        return candidates
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("http://") || lower.contains("https://") || lower.contains("goo.gl/")
    }

    private static func extractPlaceName(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"/maps/place/([^/?&]+)"#, options: .caseInsensitive) else { return nil }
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
        let candidate = extractQueryParam(named: "q", from: urlString)
            ?? extractQueryParam(named: "query", from: urlString)
        guard let qValue = candidate else { return nil }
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

    private static func extractMetaContent(from html: String?) -> [String] {
        guard let html else { return [] }
        let patterns = [
            #"<meta[^>]+(?:property|name)=["']og:title["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:title["']"#,
            #"<meta[^>]+(?:property|name)=["']og:description["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:description["']"#,
            #"<meta[^>]+itemprop=["']name["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+itemprop=["']description["'][^>]+content=["']([^"']+)["']"#,
            #"<title[^>]*>([^<]+)</title>"#
        ]
        var results: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            if let match = regex.firstMatch(in: html, options: [], range: range),
               match.numberOfRanges >= 2,
               let contentRange = Range(match.range(at: 1), in: html) {
                var value = String(html[contentRange])
                value = value
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&#39;", with: "'")
                    .replacingOccurrences(of: "&#x27;", with: "'")
                    .replacingOccurrences(of: "&quot;", with: "\"")
                for suffix in [" - Google Maps", " · Google Maps", " - Google Tìm kiếm"] {
                    if value.hasSuffix(suffix) {
                        value = String(value.dropLast(suffix.count))
                    }
                }
                let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty && !results.contains(cleaned) {
                    results.append(cleaned)
                }
            }
        }
        return results
    }

    private static func extractCoordinates(from text: String, pattern: String) -> CLLocationCoordinate2D? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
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

    // MARK: - Geocoding Fallbacks (MKLocalSearch + OpenStreetMap Nominatim)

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
            throw LinkParserError.locationNotFound(detail: nil)
        }
        let name = firstItem.name ?? query
        return (name: name, coordinate: firstItem.placemark.coordinate)
    }

    private static func searchNominatim(query: String) async -> (name: String, coordinate: CLLocationCoordinate2D)? {
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")
        components?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "countrycodes", value: "vn"),
            URLQueryItem(name: "q", value: query)
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("BandNav-iOS/1.0 (https://github.com/minhle263/bandnav-ipa)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let items = try JSONDecoder().decode([NominatimResult].self, from: data)
            guard let first = items.first,
                  let lat = Double(first.lat),
                  let lon = Double(first.lon) else {
                return nil
            }
            let shortName = first.displayName.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (name: (shortName?.isEmpty == false ? shortName! : query), coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        } catch {
            return nil
        }
    }
}

private struct NominatimResult: Decodable {
    let lat: String
    let lon: String
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case lat
        case lon
        case displayName = "display_name"
    }
}
