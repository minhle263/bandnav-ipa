import Foundation
import CoreLocation

struct PolylineProjection {
    let perpendicularDistance: Double
    let distanceFromStart: Double
    let distanceToEnd: Double
    let totalLength: Double
    let segmentBearing: Double
}

enum RouteGeometry {
    private static let earthRadiusMeters = 6_371_000.0
    private static let metersPerDegreeLat = 111_132.954
    private static let metersPerDegreeLonAtEquator = 111_319.491

    /// Great-circle Haversine distance in meters.
    static func haversineDistance(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0

        let sinHalfLat = sin(dLat / 2.0)
        let sinHalfLon = sin(dLon / 2.0)
        let h = sinHalfLat * sinHalfLat + cos(lat1) * cos(lat2) * sinHalfLon * sinHalfLon
        let clampedH = min(1.0, max(0.0, h))
        return 2.0 * earthRadiusMeters * atan2(sqrt(clampedH), sqrt(1.0 - clampedH))
    }

    /// Initial forward azimuth bearing in degrees [0, 360).
    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return (deg + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    /// Smallest unsigned angle difference in degrees [0, 180].
    static func angularDifference(_ a: Double, _ b: Double) -> Double {
        var diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        if diff > 180.0 {
            diff = 360.0 - diff
        }
        return diff
    }

    /// Signed turn angle in degrees (-180, 180]; positive is right/clockwise, negative is left/counter-clockwise.
    static func signedTurnAngle(incomingBearing: Double, outgoingBearing: Double) -> Double {
        var diff = (outgoingBearing - incomingBearing).truncatingRemainder(dividingBy: 360.0)
        if diff > 180.0 {
            diff -= 360.0
        }
        if diff <= -180.0 {
            diff += 360.0
        }
        return diff
    }

    /// Total length of a polyline in meters.
    static func polylineLength(_ coords: [CLLocationCoordinate2D]) -> Double {
        guard coords.count >= 2 else { return 0 }
        var total = 0.0
        for idx in 0..<(coords.count - 1) {
            total += haversineDistance(from: coords[idx], to: coords[idx + 1])
        }
        return total
    }

    /// Projects a coordinate onto a polyline using a local equirectangular tangent plane.
    static func project(coordinate: CLLocationCoordinate2D, onto coords: [CLLocationCoordinate2D]) -> PolylineProjection {
        guard !coords.isEmpty else {
            return PolylineProjection(
                perpendicularDistance: .greatestFiniteMagnitude,
                distanceFromStart: 0,
                distanceToEnd: 0,
                totalLength: 0,
                segmentBearing: 0
            )
        }
        guard coords.count >= 2 else {
            let d = haversineDistance(from: coordinate, to: coords[0])
            return PolylineProjection(
                perpendicularDistance: d,
                distanceFromStart: 0,
                distanceToEnd: 0,
                totalLength: 0,
                segmentBearing: 0
            )
        }

        let segmentCount = coords.count - 1
        var segmentLengths = [Double](repeating: 0, count: segmentCount)
        var totalLength = 0.0
        for i in 0..<segmentCount {
            let segLen = haversineDistance(from: coords[i], to: coords[i + 1])
            segmentLengths[i] = segLen
            totalLength += segLen
        }

        let metersPerLon = metersPerDegreeLonAtEquator * cos(coordinate.latitude * .pi / 180.0)
        var bestPerp = Double.greatestFiniteMagnitude
        var bestStart = 0.0
        var bestBearing = 0.0
        var cumulative = 0.0

        for i in 0..<segmentCount {
            let p1 = coords[i]
            let p2 = coords[i + 1]
            let ax = (p1.longitude - coordinate.longitude) * metersPerLon
            let ay = (p1.latitude - coordinate.latitude) * metersPerDegreeLat
            let bx = (p2.longitude - coordinate.longitude) * metersPerLon
            let by = (p2.latitude - coordinate.latitude) * metersPerDegreeLat

            let dx = bx - ax
            let dy = by - ay
            let segLenSq = dx * dx + dy * dy
            let t: Double
            if segLenSq < 1e-6 {
                t = 0.0
            } else {
                t = min(1.0, max(0.0, -(ax * dx + ay * dy) / segLenSq))
            }

            let qx = ax + t * dx
            let qy = ay + t * dy
            let perp = sqrt(qx * qx + qy * qy)
            let distStart = cumulative + t * segmentLengths[i]

            // Strictly prefer > 0.1m closer matches so ties keep earlier segment progress along the leg.
            if perp < bestPerp - 0.1 {
                bestPerp = perp
                bestStart = distStart
                bestBearing = bearing(from: p1, to: p2)
            }
            cumulative += segmentLengths[i]
        }

        return PolylineProjection(
            perpendicularDistance: bestPerp,
            distanceFromStart: bestStart,
            distanceToEnd: max(0.0, totalLength - bestStart),
            totalLength: totalLength,
            segmentBearing: bestBearing
        )
    }

    /// Computes geometric turn angle between the tail of an incoming leg and the head of an outgoing leg.
    static func turnAngle(incoming: [CLLocationCoordinate2D], outgoing: [CLLocationCoordinate2D]) -> Double? {
        guard incoming.count >= 2, outgoing.count >= 2 else { return nil }

        let endPt = incoming[incoming.count - 1]
        var backPt = incoming[0]
        var backAccum = 0.0
        for idx in stride(from: incoming.count - 2, through: 0, by: -1) {
            backAccum += haversineDistance(from: incoming[idx], to: incoming[idx + 1])
            if backAccum >= 15.0 {
                backPt = incoming[idx]
                break
            }
        }

        let startPt = outgoing[0]
        var fwdPt = outgoing[outgoing.count - 1]
        var fwdAccum = 0.0
        for idx in 1..<outgoing.count {
            fwdAccum += haversineDistance(from: outgoing[idx - 1], to: outgoing[idx])
            if fwdAccum >= 15.0 {
                fwdPt = outgoing[idx]
                break
            }
        }

        guard haversineDistance(from: backPt, to: endPt) >= 0.5,
              haversineDistance(from: startPt, to: fwdPt) >= 0.5 else {
            return nil
        }

        let inBearing = bearing(from: backPt, to: endPt)
        let outBearing = bearing(from: startPt, to: fwdPt)
        return signedTurnAngle(incomingBearing: inBearing, outgoingBearing: outBearing)
    }
}
