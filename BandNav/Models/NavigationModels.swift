import Foundation
import CoreLocation

enum RoutingProvider: String, CaseIterable, Identifiable {
    case googleRoutes = "googleRoutes"
    case osrm = "osrm"
    case appleMapKit = "appleMapKit"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .googleRoutes:
            return "Google Routes API (Xe máy / Đường VN)"
        case .osrm:
            return "OSRM / OpenStreetMap (Miễn phí, không cần Key)"
        case .appleMapKit:
            return "Apple MapKit (Miễn phí, không cần Key)"
        }
    }
}

enum TravelVehicle: String, CaseIterable, Identifiable {
    case motorcycle = "TWO_WHEELER"
    case car = "DRIVE"
    case walking = "WALK"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .motorcycle:
            return "Xe máy"
        case .car:
            return "Ô tô"
        case .walking:
            return "Đi bộ"
        }
    }
}

enum ManeuverType: String, CaseIterable {
    case straight
    case turnRight
    case turnLeft
    case slightRight
    case slightLeft
    case uTurn
    case roundabout
    case arrive

    var vietnameseTitle: String {
        switch self {
        case .straight:
            return "ĐI THẲNG"
        case .turnRight:
            return "RẼ PHẢI"
        case .turnLeft:
            return "RẼ TRÁI"
        case .slightRight:
            return "CHẾCH PHẢI"
        case .slightLeft:
            return "CHẾCH TRÁI"
        case .uTurn:
            return "QUAY ĐẦU"
        case .roundabout:
            return "VÒNG XUYẾN"
        case .arrive:
            return "TỚI ĐÍCH"
        }
    }

    /// Uses only symbols verified crisp on Mi Band 8 Music Control screen.
    var compactArrow: String {
        switch self {
        case .straight:
            return "↑"
        case .turnRight, .slightRight, .roundabout:
            return "→"
        case .turnLeft, .slightLeft, .uTurn:
            return "←"
        case .arrive:
            return "•"
        }
    }

    static func fromGoogleManeuver(_ raw: String?) -> ManeuverType {
        guard let value = raw?.uppercased() else { return .straight }
        switch value {
        case "TURN_RIGHT", "TURN_SHARP_RIGHT", "RAMP_RIGHT", "FORK_RIGHT":
            return .turnRight
        case "TURN_LEFT", "TURN_SHARP_LEFT", "RAMP_LEFT", "FORK_LEFT":
            return .turnLeft
        case "TURN_SLIGHT_RIGHT":
            return .slightRight
        case "TURN_SLIGHT_LEFT":
            return .slightLeft
        case "UTURN_LEFT", "UTURN_RIGHT":
            return .uTurn
        case "ROUNDABOUT_LEFT", "ROUNDABOUT_RIGHT":
            return .roundabout
        case "DESTINATION", "ARRIVE":
            return .arrive
        case "DEPART", "STRAIGHT", "NAME_CHANGE", "MERGE", "FERRY", "FERRY_TRAIN":
            return .straight
        default:
            if value.contains("ROUNDABOUT") { return .roundabout }
            if value.contains("UTURN") { return .uTurn }
            if value.contains("SLIGHT_RIGHT") { return .slightRight }
            if value.contains("SLIGHT_LEFT") { return .slightLeft }
            if value.contains("RIGHT") { return .turnRight }
            if value.contains("LEFT") { return .turnLeft }
            return .straight
        }
    }

    static func fromMapKitInstruction(_ text: String) -> ManeuverType {
        let lower = text.lowercased()
        if lower.contains("vòng xuyến") || lower.contains("roundabout") || lower.contains("bùng binh") {
            return .roundabout
        }
        if lower.contains("quay đầu") || lower.contains("u-turn") {
            return .uTurn
        }
        if lower.contains("chếch phải") || lower.contains("slight right") || lower.contains("keep right") || lower.contains("đi chếch sang phải") {
            return .slightRight
        }
        if lower.contains("chếch trái") || lower.contains("slight left") || lower.contains("keep left") || lower.contains("đi chếch sang trái") {
            return .slightLeft
        }
        if lower.contains("rẽ phải") || lower.contains("turn right") || lower.contains("quẹo phải") {
            return .turnRight
        }
        if lower.contains("rẽ trái") || lower.contains("turn left") || lower.contains("quẹo trái") {
            return .turnLeft
        }
        if lower.contains("đích") || lower.contains("destination") || lower.contains("arrive") {
            return .arrive
        }
        return .straight
    }

    static func fromOSRM(type: String?, modifier: String?) -> ManeuverType {
        let t = (type ?? "").lowercased()
        let m = (modifier ?? "").lowercased()

        if t == "arrive" {
            return .arrive
        }
        if t == "roundabout" || t == "rotary" || t == "exit roundabout" || t == "exit rotary" {
            return .roundabout
        }
        if m.contains("uturn") {
            return .uTurn
        }
        if m.contains("slight right") {
            return .slightRight
        }
        if m.contains("slight left") {
            return .slightLeft
        }
        if m.contains("right") {
            return .turnRight
        }
        if m.contains("left") {
            return .turnLeft
        }
        return .straight
    }
}

struct RouteStep: Identifiable {
    let id = UUID()
    let maneuver: ManeuverType
    let instruction: String
    let streetName: String
    let distanceMeters: Double
    let durationSeconds: Double
    let startCoordinate: CLLocationCoordinate2D
    let endCoordinate: CLLocationCoordinate2D
}

struct ActiveRoute {
    let destinationName: String
    let destinationCoordinate: CLLocationCoordinate2D
    let totalDistanceMeters: Double
    let totalDurationSeconds: Double
    let polylineCoordinates: [CLLocationCoordinate2D]
    let steps: [RouteStep]
    let providerUsed: RoutingProvider
}
