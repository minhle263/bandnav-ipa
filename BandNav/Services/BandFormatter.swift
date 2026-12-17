import Foundation

enum BandFormatter {
    /// Target column width for leading-space centering on Mi Band 8 notification view.
    private static let centerColumnWidth = 15

    static func formatNotification(
        maneuver: ManeuverType,
        distanceToTurnMeters: Double,
        streetName: String,
        remainingDistanceMeters: Double,
        remainingSeconds: Double
    ) -> (title: String, body: String) {
        let title = "BandNav"
        let header = center(maneuver.vietnameseTitle)
        let distanceLine = center(formatDistanceUppercase(distanceToTurnMeters))
        let arrowLines = calibratedArrowLines(for: maneuver)

        let shortStreet = abbreviateStreet(streetName)
        let summary = "\(formatCompactDistance(remainingDistanceMeters)) (\(formatDurationMinutes(remainingSeconds)))"

        var lines: [String] = [
            header,
            distanceLine,
            ""
        ]
        lines.append(contentsOf: arrowLines)

        // Omit second blank line if street name is long so everything fits on one Band 8 screen.
        if shortStreet.count <= 12 {
            lines.append("")
        }
        lines.append(center(shortStreet))
        lines.append(center(summary))

        return (title: title, body: lines.joined(separator: "\n"))
    }

    static func formatNowPlaying(
        maneuver: ManeuverType,
        distanceToTurnMeters: Double,
        streetName: String,
        remainingSeconds: Double
    ) -> (title: String, artist: String) {
        let distText = formatCompactDistance(distanceToTurnMeters)
        let title = "\(maneuver.compactArrow) \(maneuver.vietnameseTitle) \(distText)"
        let shortStreet = abbreviateStreet(streetName)
        let eta = formatDurationMinutes(remainingSeconds)
        let artist = "\(shortStreet) (\(eta))"
        return (title: title, artist: artist)
    }

    // MARK: - Calibrated Mi Band 8 Arrow Templates (1 space ≈ 0.365 block width)

    private static func calibratedArrowLines(for maneuver: ManeuverType) -> [String] {
        switch maneuver {
        case .turnRight:
            return [
                "          ◣",
                "    ███▶",
                "    █   ◤",
                "    █"
            ]
        case .turnLeft:
            return [
                "      ◢",
                "    ◀███",
                "      ◥   █",
                "           █"
            ]
        case .straight:
            return [
                "        ▲",
                "     ◢█◣",
                "       █",
                "       █"
            ]
        case .slightRight:
            return [
                "         █▶",
                "       ◢█◤",
                "     ◢█",
                "     █"
            ]
        case .slightLeft:
            return [
                "     ◀█",
                "     ◥█◣",
                "       █◣",
                "         █"
            ]
        case .uTurn:
            return [
                "    ▄██▄",
                "    █     █",
                "    ▼     █",
                "            █"
            ]
        case .roundabout:
            return [
                "      ▄█▄",
                "    █   █▶",
                "      ▀█▀",
                "        █"
            ]
        case .arrive:
            return [
                "       ▲",
                "     ███",
                "     ███",
                "       ▼"
            ]
        }
    }

    // MARK: - Formatting Helpers

    private static func center(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let padCount = max(0, (centerColumnWidth - trimmed.count) / 2)
        return String(repeating: " ", count: padCount) + trimmed
    }

    static func formatDistanceUppercase(_ meters: Double) -> String {
        let clamped = max(0, meters)
        if clamped < 1000 {
            let rounded: Int
            if clamped < 15 {
                rounded = Int(round(clamped))
            } else if clamped < 100 {
                rounded = Int(round(clamped / 5.0) * 5)
            } else {
                rounded = Int(round(clamped / 10.0) * 10)
            }
            return "\(rounded) MÉT"
        } else {
            let km = clamped / 1000.0
            let formatted = String(format: "%.1f", km).replacingOccurrences(of: ".", with: ",")
            return "\(formatted) KM"
        }
    }

    static func formatCompactDistance(_ meters: Double) -> String {
        let clamped = max(0, meters)
        if clamped < 1000 {
            let rounded: Int
            if clamped < 20 {
                rounded = Int(round(clamped))
            } else if clamped < 100 {
                rounded = Int(round(clamped / 5.0) * 5)
            } else {
                rounded = Int(round(clamped / 10.0) * 10)
            }
            return "\(rounded)m"
        } else {
            let km = clamped / 1000.0
            let formatted = String(format: "%.1f", km).replacingOccurrences(of: ".", with: ",")
            return "\(formatted)km"
        }
    }

    static func formatDurationMinutes(_ seconds: Double) -> String {
        let mins = max(1, Int(round(seconds / 60.0)))
        return "\(mins)p"
    }

    static func abbreviateStreet(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty {
            return "Đường hiện tại"
        }

        let replacements: [(String, String)] = [
            ("Đường ", "Đ. "),
            ("đường ", "Đ. "),
            ("Phố ", "P. "),
            ("phố ", "P. "),
            ("Đại lộ ", "ĐL. "),
            ("đại lộ ", "ĐL. "),
            ("Quốc lộ ", "QL"),
            ("quốc lộ ", "QL"),
            ("Tỉnh lộ ", "TL"),
            ("tỉnh lộ ", "TL"),
            ("Hẻm ", "H. "),
            ("hẻm ", "H. "),
            ("Nguyễn ", "Ng. "),
            ("Trần ", "Tr. "),
            ("Hoàng ", "H. "),
            ("Phạm ", "Ph. ")
        ]

        for (target, replacement) in replacements {
            result = result.replacingOccurrences(of: target, with: replacement)
        }

        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }

        if result.count > 16 {
            let prefix = result.prefix(15)
            return String(prefix) + "…"
        }
        return result
    }
}
