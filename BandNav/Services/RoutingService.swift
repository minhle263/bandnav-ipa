import Foundation
import CoreLocation
import MapKit

enum RoutingError: LocalizedError {
    case missingApiKey
    case invalidResponse
    case noRouteFound
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .missingApiKey:
            return "Chưa nhập Google Routes API Key trong Cài đặt."
        case .invalidResponse:
            return "Phản hồi từ máy chủ dẫn đường không hợp lệ."
        case .noRouteFound:
            return "Không tìm thấy tuyến đường phù hợp giữa hai điểm."
        case .apiError(let message):
            return "Lỗi Google Routes API: \(message)"
        }
    }
}

enum RoutingService {
    static func fetchRoute(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        destinationName: String,
        provider: RoutingProvider,
        vehicle: TravelVehicle,
        googleApiKey: String
    ) async throws -> ActiveRoute {
        switch provider {
        case .googleRoutes:
            let trimmedKey = googleApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else {
                throw RoutingError.missingApiKey
            }
            return try await fetchGoogleRoute(
                origin: origin,
                destination: destination,
                destinationName: destinationName,
                vehicle: vehicle,
                apiKey: trimmedKey
            )
        case .osrm:
            return try await fetchOSRMRoute(
                origin: origin,
                destination: destination,
                destinationName: destinationName,
                vehicle: vehicle
            )
        case .appleMapKit:
            return try await fetchAppleMapKitRoute(
                origin: origin,
                destination: destination,
                destinationName: destinationName,
                vehicle: vehicle
            )
        }
    }

    // MARK: - Google Routes API v2

    private static func fetchGoogleRoute(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        destinationName: String,
        vehicle: TravelVehicle,
        apiKey: String
    ) async throws -> ActiveRoute {
        guard let url = URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes") else {
            throw RoutingError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue(
            "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline,routes.legs.steps.navigationInstruction,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,routes.legs.steps.startLocation.latLng,routes.legs.steps.endLocation.latLng,routes.legs.steps.polyline.encodedPolyline",
            forHTTPHeaderField: "X-Goog-FieldMask"
        )

        var body: [String: Any] = [
            "origin": [
                "location": [
                    "latLng": [
                        "latitude": origin.latitude,
                        "longitude": origin.longitude
                    ]
                ]
            ],
            "destination": [
                "location": [
                    "latLng": [
                        "latitude": destination.latitude,
                        "longitude": destination.longitude
                    ]
                ]
            ],
            "travelMode": vehicle.rawValue,
            "languageCode": "vi",
            "units": "METRIC"
        ]

        // TRAFFIC_AWARE is invalid when travelMode is WALK in Google Routes API v2.
        if vehicle != .walking {
            body["routingPreference"] = "TRAFFIC_AWARE"
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw RoutingError.invalidResponse
        }

        if httpResponse.statusCode != 200 {
            if let errorEnvelope = try? JSONDecoder().decode(GoogleErrorEnvelope.self, from: data) {
                throw RoutingError.apiError(errorEnvelope.error.message)
            }
            throw RoutingError.apiError("HTTP \(httpResponse.statusCode)")
        }

        let decoded = try JSONDecoder().decode(GoogleRoutesResponse.self, from: data)
        guard let firstRoute = decoded.routes?.first else {
            throw RoutingError.noRouteFound
        }

        let encodedPolyline = firstRoute.polyline?.encodedPolyline ?? ""
        var polyline = PolylineDecoder.decode(encodedPolyline)
        if polyline.isEmpty {
            polyline = [origin, destination]
        }

        let totalDistance = Double(firstRoute.distanceMeters ?? 0)
        let totalDuration = parseDurationSeconds(firstRoute.duration)

        let rawSteps = firstRoute.legs?.first?.steps ?? []
        let parsedSteps: [RouteStep] = rawSteps.compactMap { step in
            let start = step.startLocation?.latLng.map {
                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            } ?? origin
            let end = step.endLocation?.latLng.map {
                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            } ?? destination

            let decodedStepCoords = PolylineDecoder.decode(step.polyline?.encodedPolyline ?? "")
            let coords = decodedStepCoords.count >= 2 ? decodedStepCoords : [start, end]

            let instruction = step.navigationInstruction?.instructions ?? ""
            let maneuver = ManeuverType.fromGoogleManeuver(step.navigationInstruction?.maneuver)
            let street = extractStreetName(from: instruction, fallback: destinationName)

            return RouteStep(
                maneuver: maneuver,
                instruction: instruction,
                streetName: street,
                distanceMeters: Double(step.distanceMeters ?? 0),
                durationSeconds: parseDurationSeconds(step.staticDuration),
                startCoordinate: start,
                endCoordinate: end,
                coordinates: coords
            )
        }

        let steps = normalizeSteps(
            parsedSteps,
            origin: origin,
            destination: destination,
            destinationName: destinationName,
            totalDistance: totalDistance,
            totalDuration: totalDuration
        )

        return ActiveRoute(
            destinationName: destinationName,
            destinationCoordinate: destination,
            totalDistanceMeters: totalDistance,
            totalDurationSeconds: totalDuration,
            polylineCoordinates: polyline,
            steps: steps,
            providerUsed: .googleRoutes
        )
    }

    // MARK: - OSRM (Free OpenStreetMap Routing)

    private static func fetchOSRMRoute(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        destinationName: String,
        vehicle: TravelVehicle
    ) async throws -> ActiveRoute {
        let profile = (vehicle == .walking) ? "foot" : "driving"
        let urlString = "https://router.project-osrm.org/route/v1/\(profile)/\(origin.longitude),\(origin.latitude);\(destination.longitude),\(destination.latitude)?steps=true&geometries=polyline&overview=full"
        guard let url = URL(string: urlString) else {
            throw RoutingError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("BandNav-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw RoutingError.invalidResponse
        }

        let decoded = try JSONDecoder().decode(OSRMResponse.self, from: data)
        if httpResponse.statusCode != 200 || decoded.code != "Ok" {
            if let message = decoded.message, !message.isEmpty {
                throw RoutingError.apiError("OSRM: \(message)")
            }
            throw RoutingError.noRouteFound
        }

        guard let firstRoute = decoded.routes?.first else {
            throw RoutingError.noRouteFound
        }

        var polyline = PolylineDecoder.decode(firstRoute.geometry ?? "")
        if polyline.isEmpty {
            polyline = [origin, destination]
        }

        let rawSteps = firstRoute.legs?.first?.steps ?? []
        var parsedSteps: [RouteStep] = []
        for idx in rawSteps.indices {
            let step = rawSteps[idx]
            let startCoord: CLLocationCoordinate2D
            if let loc = step.maneuver?.location, loc.count >= 2 {
                startCoord = CLLocationCoordinate2D(latitude: loc[1], longitude: loc[0])
            } else {
                startCoord = origin
            }

            let endCoord: CLLocationCoordinate2D
            if idx + 1 < rawSteps.count, let nextLoc = rawSteps[idx + 1].maneuver?.location, nextLoc.count >= 2 {
                endCoord = CLLocationCoordinate2D(latitude: nextLoc[1], longitude: nextLoc[0])
            } else {
                endCoord = destination
            }

            let decodedStepCoords = PolylineDecoder.decode(step.geometry ?? "")
            let coords = decodedStepCoords.count >= 2 ? decodedStepCoords : [startCoord, endCoord]

            let maneuver = ManeuverType.fromOSRM(
                type: step.maneuver?.type,
                modifier: step.maneuver?.modifier
            )
            let rawName = (step.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let street = (maneuver == .arrive || rawName.isEmpty) ? destinationName : rawName

            parsedSteps.append(
                RouteStep(
                    maneuver: maneuver,
                    instruction: "\(maneuver.vietnameseTitle) • \(street)",
                    streetName: street,
                    distanceMeters: step.distance ?? 0,
                    durationSeconds: step.duration ?? 0,
                    startCoordinate: startCoord,
                    endCoordinate: endCoord,
                    coordinates: coords
                )
            )
        }

        let steps = normalizeSteps(
            parsedSteps,
            origin: origin,
            destination: destination,
            destinationName: destinationName,
            totalDistance: firstRoute.distance ?? 0,
            totalDuration: firstRoute.duration ?? 0
        )

        return ActiveRoute(
            destinationName: destinationName,
            destinationCoordinate: destination,
            totalDistanceMeters: firstRoute.distance ?? 0,
            totalDurationSeconds: firstRoute.duration ?? 0,
            polylineCoordinates: polyline,
            steps: steps,
            providerUsed: .osrm
        )
    }

    // MARK: - Apple MapKit Fallback

    private static func fetchAppleMapKitRoute(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        destinationName: String,
        vehicle: TravelVehicle
    ) async throws -> ActiveRoute {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = (vehicle == .walking) ? .walking : .automobile
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        let response = try await directions.calculate()
        guard let mkRoute = response.routes.first else {
            throw RoutingError.noRouteFound
        }

        let polyline = extractCoordinates(from: mkRoute.polyline)
        let totalDistance = mkRoute.distance
        let totalDuration = mkRoute.expectedTravelTime

        var rawSteps: [RouteStep] = []
        for mkStep in mkRoute.steps {
            let instruction = mkStep.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            if instruction.isEmpty && mkStep.distance < 2 {
                continue
            }
            let stepCoords = extractCoordinates(from: mkStep.polyline)
            let startCoord = stepCoords.first ?? origin
            let endCoord = stepCoords.last ?? destination
            let coords = stepCoords.count >= 2 ? stepCoords : [startCoord, endCoord]

            var maneuver = ManeuverType.fromMapKitInstruction(instruction)
            let lowerInstruction = instruction.lowercased()
            if let prevStep = rawSteps.last,
               maneuver == .straight,
               !lowerInstruction.contains("thẳng"),
               !lowerInstruction.contains("straight"),
               let angle = RouteGeometry.turnAngle(incoming: prevStep.coordinates, outgoing: coords),
               abs(angle) >= 35 {
                maneuver = ManeuverType.fromTurnAngle(angle)
            }

            let street = extractStreetName(from: instruction, fallback: destinationName)
            let estimatedDuration = totalDistance > 0 ? totalDuration * (mkStep.distance / totalDistance) : 0

            rawSteps.append(
                RouteStep(
                    maneuver: maneuver,
                    instruction: instruction.isEmpty ? "Đi theo tuyến đường" : instruction,
                    streetName: street,
                    distanceMeters: mkStep.distance,
                    durationSeconds: estimatedDuration,
                    startCoordinate: startCoord,
                    endCoordinate: endCoord,
                    coordinates: coords
                )
            )
        }

        let steps = normalizeSteps(
            rawSteps,
            origin: origin,
            destination: destination,
            destinationName: destinationName,
            totalDistance: totalDistance,
            totalDuration: totalDuration
        )

        return ActiveRoute(
            destinationName: destinationName,
            destinationCoordinate: destination,
            totalDistanceMeters: totalDistance,
            totalDurationSeconds: totalDuration,
            polylineCoordinates: polyline,
            steps: steps,
            providerUsed: .appleMapKit
        )
    }

    // MARK: - Helpers

    /// Standardizes steps across providers so trailing zero-length arrivals are dropped and
    /// consecutive non-turn straight street-name changes are merged into one clean leg.
    private static func normalizeSteps(
        _ rawSteps: [RouteStep],
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        destinationName: String,
        totalDistance: Double,
        totalDuration: Double
    ) -> [RouteStep] {
        var steps = rawSteps
        while steps.count > 1,
              let last = steps.last,
              last.maneuver == .arrive,
              last.distanceMeters < 2.0 {
            steps.removeLast()
        }

        var merged: [RouteStep] = []
        for (idx, step) in steps.enumerated() {
            if idx > 0, step.maneuver == .straight, let prev = merged.last {
                var combinedCoords = prev.coordinates
                for pt in step.coordinates {
                    if let lastPt = combinedCoords.last {
                        if RouteGeometry.haversineDistance(from: lastPt, to: pt) > 0.5 {
                            combinedCoords.append(pt)
                        }
                    } else {
                        combinedCoords.append(pt)
                    }
                }
                merged[merged.count - 1] = RouteStep(
                    maneuver: prev.maneuver,
                    instruction: prev.instruction,
                    streetName: prev.streetName,
                    distanceMeters: prev.distanceMeters + step.distanceMeters,
                    durationSeconds: prev.durationSeconds + step.durationSeconds,
                    startCoordinate: prev.startCoordinate,
                    endCoordinate: step.endCoordinate,
                    coordinates: combinedCoords
                )
            } else {
                merged.append(step)
            }
        }

        if merged.isEmpty {
            merged.append(
                RouteStep(
                    maneuver: .arrive,
                    instruction: "Đi tới \(destinationName)",
                    streetName: destinationName,
                    distanceMeters: totalDistance,
                    durationSeconds: totalDuration,
                    startCoordinate: origin,
                    endCoordinate: destination,
                    coordinates: [origin, destination]
                )
            )
        }
        return merged
    }

    private static func extractCoordinates(from polyline: MKPolyline) -> [CLLocationCoordinate2D] {
        let count = polyline.pointCount
        guard count > 0 else { return [] }
        let points = polyline.points()
        var coords: [CLLocationCoordinate2D] = []
        coords.reserveCapacity(count)
        for idx in 0..<count {
            coords.append(points[idx].coordinate)
        }
        return coords
    }

    private static func parseDurationSeconds(_ raw: String?) -> Double {
        guard let raw else { return 0 }
        let numeric = raw.replacingOccurrences(of: "s", with: "")
        return Double(numeric) ?? 0
    }

    private static func extractStreetName(from instruction: String, fallback: String) -> String {
        let firstLine = instruction.components(separatedBy: .newlines).first ?? instruction
        let markers = ["vào ", "trên ", "theo ", "sang ", "onto ", "on "]
        for marker in markers {
            if let range = firstLine.range(of: marker, options: .caseInsensitive) {
                var candidate = String(firstLine[range.upperBound...])
                for stopToken in ["Đi qua", "qua ", "về phía", "toward", ","] {
                    if let stopRange = candidate.range(of: stopToken, options: .caseInsensitive) {
                        candidate = String(candidate[..<stopRange.lowerBound])
                    }
                }
                let cleaned = candidate.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        let cleanedFallback = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanedFallback.isEmpty ? fallback : cleanedFallback
    }
}

// MARK: - Google Routes API v2 Codable Models

private struct GoogleRoutesResponse: Decodable {
    let routes: [GoogleRoute]?
}

private struct GoogleRoute: Decodable {
    let distanceMeters: Int?
    let duration: String?
    let polyline: GooglePolyline?
    let legs: [GoogleLeg]?
}

private struct GooglePolyline: Decodable {
    let encodedPolyline: String?
}

private struct GoogleLeg: Decodable {
    let steps: [GoogleStep]?
}

private struct GoogleStep: Decodable {
    let distanceMeters: Int?
    let staticDuration: String?
    let navigationInstruction: GoogleNavigationInstruction?
    let startLocation: GoogleLocationWrapper?
    let endLocation: GoogleLocationWrapper?
    let polyline: GooglePolyline?
}

private struct GoogleNavigationInstruction: Decodable {
    let maneuver: String?
    let instructions: String?
}

private struct GoogleLocationWrapper: Decodable {
    let latLng: GoogleLatLng?
}

private struct GoogleLatLng: Decodable {
    let latitude: Double
    let longitude: Double
}

private struct GoogleErrorEnvelope: Decodable {
    let error: GoogleAPIErrorDetail
}

private struct GoogleAPIErrorDetail: Decodable {
    let message: String
}

// MARK: - OSRM Codable Models

private struct OSRMResponse: Decodable {
    let code: String?
    let message: String?
    let routes: [OSRMRoute]?
}

private struct OSRMRoute: Decodable {
    let distance: Double?
    let duration: Double?
    let geometry: String?
    let legs: [OSRMLeg]?
}

private struct OSRMLeg: Decodable {
    let steps: [OSRMStep]?
}

private struct OSRMStep: Decodable {
    let distance: Double?
    let duration: Double?
    let name: String?
    let geometry: String?
    let maneuver: OSRMManeuver?
}

private struct OSRMManeuver: Decodable {
    let type: String?
    let modifier: String?
    let location: [Double]?
}
