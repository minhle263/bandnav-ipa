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
        let rules: [(tokens: [String], maneuver: ManeuverType)] = [
            (["vòng xuyến", "vòng xoay", "roundabout", "bùng binh"], .roundabout),
            (["quay đầu", "quay xe", "u-turn", "uturn"], .uTurn),
            // Check arrival before left/right so "Điểm đến nằm ở bên phải" maps to .arrive.
            (["đích", "điểm đến", "destination", "arrive"], .arrive),
            (["chếch phải", "chếch sang phải", "chếch về bên phải", "rẽ nhẹ sang phải", "rẽ nhẹ phải", "slight right", "keep right", "bear right", "bám làn phải", "đi bên phải"], .slightRight),
            (["chếch trái", "chếch sang trái", "chếch về bên trái", "rẽ nhẹ sang trái", "rẽ nhẹ trái", "slight left", "keep left", "bear left", "bám làn trái", "đi bên trái"], .slightLeft),
            (["rẽ phải", "rẽ sang phải", "rẽ ngoặt sang phải", "rẽ ngoặt phải", "quẹo phải", "ngoặt phải", "sang phải", "turn right", "sharp right", "take the right", "exit right"], .turnRight),
            (["rẽ trái", "rẽ sang trái", "rẽ ngoặt sang trái", "rẽ ngoặt trái", "quẹo trái", "ngoặt trái", "sang trái", "turn left", "sharp left", "take the left", "exit left"], .turnLeft)
        ]

        for rule in rules {
            if rule.tokens.contains(where: { lower.contains($0) }) {
                return rule.maneuver
            }
        }
        return .straight
    }

    static func fromOSRM(type: String?, modifier: String?) -> ManeuverType {
        let t = (type ?? "").lowercased()
        let m = (modifier ?? "").lowercased()

        if t == "depart" {
            return .straight
        }
        if t == "arrive" {
            return .arrive
        }
        if t.contains("roundabout") || t.contains("rotary") {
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

    static func fromTurnAngle(_ signedDegrees: Double) -> ManeuverType {
        if abs(signedDegrees) >= 145 {
            return .uTurn
        }
        if signedDegrees >= 45 {
            return .turnRight
        }
        if signedDegrees <= -45 {
            return .turnLeft
        }
        if signedDegrees >= 22 {
            return .slightRight
        }
        if signedDegrees <= -22 {
            return .slightLeft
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
    let coordinates: [CLLocationCoordinate2D]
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
