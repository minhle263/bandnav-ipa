import Foundation
import CoreLocation

enum PolylineDecoder {
    static func decode(_ encodedPolyline: String) -> [CLLocationCoordinate2D] {
        guard !encodedPolyline.isEmpty else { return [] }

        let bytes = Array(encodedPolyline.utf8)
        var coordinates: [CLLocationCoordinate2D] = []
        var index = 0
        var lat = 0
        var lng = 0

        while index < bytes.count {
            var shift = 0
            var result = 0
            var byte = 0

            repeat {
                guard index < bytes.count else { return coordinates }
                byte = Int(bytes[index]) - 63
                index += 1
                result |= (byte & 0x1F) << shift
                shift += 5
            } while byte >= 0x20

            let deltaLat = (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
            lat += deltaLat

            shift = 0
            result = 0
            repeat {
                guard index < bytes.count else { return coordinates }
                byte = Int(bytes[index]) - 63
                index += 1
                result |= (byte & 0x1F) << shift
                shift += 5
            } while byte >= 0x20

            let deltaLng = (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
            lng += deltaLng

            let coordinate = CLLocationCoordinate2D(
                latitude: Double(lat) / 1e5,
                longitude: Double(lng) / 1e5
            )
            coordinates.append(coordinate)
        }

        return coordinates
    }
}
