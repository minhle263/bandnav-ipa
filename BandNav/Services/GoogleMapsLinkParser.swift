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
            return "Không tìm thấy tọa độ từ link hoặc địa chỉ này. Hãy thử copy lại link từ Google Maps hoặc gõ tên đường rõ hơn."
        }
    }
}

enum GoogleMapsLinkParser {
    static func parse(_ rawInput: String, near userLocation: CLLocationCoordinate2D?) async throws -> (name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LinkParserError.emptyInput
        }

        // 1. Check direct "lat, lng" input
        if let directCoord = extractCoordinates(
            from: trimmed,
            pattern: #"^\s*(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)\s*$"#
        ) {
            return (name: "Điểm đã chọn", coordinate: directCoord)
        }

        // 2. Check URL input (including maps.app.goo.gl short links)
        if let extractedURL = extractFirstURL(from: trimmed) {
            let expandedURL = await resolveRedirects(for: extractedURL)
            if let parsed = parseGoogleMapsURLString(expandedURL.urlString, fallbackHTML: expandedURL.htmlSnippet) {
                return parsed
            }
            // Fallback: try parsing the original URL directly
            if let parsed = parseGoogleMapsURLString(extractedURL.absoluteString, fallbackHTML: nil) {
                return parsed
            }
        }

        // 3. Fallback: search plain text address using MKLocalSearch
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
        request.timeoutInterval = 10
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let finalURL = response.url?.absoluteString ?? url.absoluteString
            let html = String(data: data, encoding: .utf8)
            return (finalURL, html)
        } catch {
            return (url.absoluteString, nil)
        }
    }

    private static func parseGoogleMapsURLString(_ urlString: String, fallbackHTML: String?) -> (name: String, coordinate: CLLocationCoordinate2D)? {
        let placeName = extractPlaceName(from: urlString) ?? "Điểm đến Google Maps"

        // Priority 1: Exact pin coordinates (!3dLAT!4dLNG)
        if let coord = extractCoordinates(from: urlString, pattern: #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#) {
            return (placeName, coord)
        }
        // Priority 2: Viewport center (@LAT,LNG)
        if let coord = extractCoordinates(from: urlString, pattern: #"@(-?\d+\.\d+),(-?\d+\.\d+)"#) {
            return (placeName, coord)
        }
        // Priority 3: Query params (q=LAT,LNG / ll=LAT,LNG / destination=LAT,LNG)
        if let coord = extractCoordinates(from: urlString, pattern: #"[?&](?:q|ll|destination)=(-?\d+\.\d+),(-?\d+\.\d+)"#) {
            return (placeName, coord)
        }

        // Priority 4: Search coordinates inside returned HTML payload if short link used meta/JS redirect
        if let html = fallbackHTML {
            if let coord = extractCoordinates(from: html, pattern: #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#) {
                let htmlName = extractPlaceName(from: html) ?? placeName
                return (htmlName, coord)
            }
            if let coord = extractCoordinates(from: html, pattern: #"@(-?\d+\.\d+),(-?\d+\.\d+)"#) {
                let htmlName = extractPlaceName(from: html) ?? placeName
                return (htmlName, coord)
            }
        }

        return nil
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
            // Default bias toward Vietnam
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
