import Foundation
import CoreLocation
import Combine
import SwiftUI
import UIKit

@MainActor
final class NavigationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @AppStorage("bandnav.googleApiKey") var googleApiKey: String = ""
    @AppStorage("bandnav.provider") private var providerRaw: String = RoutingProvider.googleRoutes.rawValue
    @AppStorage("bandnav.vehicle") private var vehicleRaw: String = TravelVehicle.motorcycle.rawValue
    @AppStorage("bandnav.enableMusicWidget") var enableMusicWidget: Bool = false {
        didSet {
            if !enableMusicWidget && isNavigating {
                NowPlayingBridge.shared.stop()
            } else if enableMusicWidget && isNavigating {
                startMusicWidgetBridge()
            }
        }
    }
    @AppStorage("bandnav.enableAutoReroute") var enableAutoReroute: Bool = true

    var provider: RoutingProvider {
        get { RoutingProvider(rawValue: providerRaw) ?? .googleRoutes }
        set {
            providerRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var vehicle: TravelVehicle {
        get { TravelVehicle(rawValue: vehicleRaw) ?? .motorcycle }
        set {
            vehicleRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    @Published var userLocation: CLLocation?
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var activeRoute: ActiveRoute?
    @Published var isNavigating: Bool = false
    @Published var isLoadingRoute: Bool = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    @Published var currentStepIndex: Int = 0
    @Published var distanceToCurrentTurn: Double = 0
    @Published var remainingDistance: Double = 0
    @Published var remainingSeconds: Double = 0

    @Published var previewTitle: String = "BandNav"
    @Published var previewBody: String = ""
    @Published var previewMusicTitle: String = ""
    @Published var previewMusicArtist: String = ""

    private let locationManager = CLLocationManager()
    private let milestones = [50, 20]
    private let milestoneTriggerLeadMeters: Double = 3.0
    private var firedMilestones: Set<Int> = []
    private var offRouteCount: Int = 0
    private var lastRerouteDate: Date = .distantPast
    private var lastNowPlayingMeters: Double = -1

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus

        // Initialize default Band 8 preview text
        let sample = BandFormatter.formatNotification(
            maneuver: .turnRight,
            distanceToTurnMeters: 50,
            streetName: "Đường Nguyễn Huệ",
            remainingDistanceMeters: 2300,
            remainingSeconds: 360
        )
        previewTitle = sample.title
        previewBody = sample.body
    }

    func requestPermissions() {
        locationManager.requestAlwaysAuthorization()
        locationManager.startUpdatingLocation()
        Task {
            _ = await BandNotifier.shared.requestPermission()
        }
    }

    func searchAndPreviewRoute(input: String) async {
        errorMessage = nil
        statusMessage = nil
        isLoadingRoute = true
        defer { isLoadingRoute = false }

        do {
            let parsed = try await GoogleMapsLinkParser.parse(input, near: userLocation?.coordinate)
            guard let origin = userLocation?.coordinate else {
                errorMessage = "Chưa lấy được vị trí GPS hiện tại. Hãy bật Định vị và đợi vài giây."
                locationManager.requestAlwaysAuthorization()
                locationManager.startUpdatingLocation()
                return
            }

            let effectiveProvider = resolveEffectiveProvider()
            let route = try await RoutingService.fetchRoute(
                origin: origin,
                destination: parsed.coordinate,
                destinationName: parsed.name,
                provider: effectiveProvider,
                vehicle: vehicle,
                googleApiKey: googleApiKey
            )

            activeRoute = route
            currentStepIndex = 0
            firedMilestones.removeAll()
            recalculateMetrics(from: CLLocation(latitude: origin.latitude, longitude: origin.longitude))
            updateLivePreviewStrings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectDestinationOnMap(coordinate: CLLocationCoordinate2D) async {
        errorMessage = nil
        statusMessage = nil
        isLoadingRoute = true
        defer { isLoadingRoute = false }

        guard let origin = userLocation?.coordinate else {
            errorMessage = "Chưa lấy được vị trí GPS hiện tại. Hãy bật Định vị và đợi vài giây."
            locationManager.requestAlwaysAuthorization()
            locationManager.startUpdatingLocation()
            return
        }

        var placeName = "Điểm ghim trên bản đồ"
        let geocoder = CLGeocoder()
        if let placemarks = try? await geocoder.reverseGeocodeLocation(
            CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        ), let first = placemarks.first {
            let candidate = first.thoroughfare ?? first.name ?? first.subLocality
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                placeName = candidate
            }
        }

        do {
            let effectiveProvider = resolveEffectiveProvider()
            let route = try await RoutingService.fetchRoute(
                origin: origin,
                destination: coordinate,
                destinationName: placeName,
                provider: effectiveProvider,
                vehicle: vehicle,
                googleApiKey: googleApiKey
            )
            activeRoute = route
            currentStepIndex = 0
            firedMilestones.removeAll()
            recalculateMetrics(from: CLLocation(latitude: origin.latitude, longitude: origin.longitude))
            updateLivePreviewStrings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startNavigation() {
        guard let route = activeRoute, !route.steps.isEmpty else { return }

        if authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
        } else {
            locationManager.requestAlwaysAuthorization()
        }

        locationManager.startUpdatingLocation()
        isNavigating = true
        currentStepIndex = 0
        firedMilestones.removeAll()
        offRouteCount = 0
        lastNowPlayingMeters = -1

        if let userLocation {
            recalculateMetrics(from: userLocation)
        }

        // Pre-mark any milestones already larger than starting turn distance so we don't duplicate alerts
        markPassedMilestones(currentDistance: distanceToCurrentTurn)
        let delay: TimeInterval = (UIApplication.shared.applicationState == .active) ? 5 : 0
        sendCurrentTurnAlert(delaySeconds: delay)
        if delay > 0 {
            statusMessage = "Đã hẹn gửi lên Mi Band sau 5 giây — bấm khóa màn hình iPhone ngay!"
        }

        if enableMusicWidget {
            startMusicWidgetBridge()
        }
    }

    func stopNavigation() {
        isNavigating = false
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        NowPlayingBridge.shared.stop()
        BandNotifier.shared.clearAllAlerts()
        statusMessage = nil
    }

    func resendCurrentStepToBand() {
        let delay: TimeInterval = (UIApplication.shared.applicationState == .active) ? 5 : 0
        sendCurrentTurnAlert(delaySeconds: delay)
        if delay > 0 {
            statusMessage = "Đã hẹn gửi lại lên Mi Band sau 5 giây — khóa màn hình ngay!"
        }
    }

    func runHomeDemoSequence() {
        BandNotifier.shared.clearAllAlerts()

        let demoSamples: [(ManeuverType, Double, String, Double, Double)]
        if let route = activeRoute, !route.steps.isEmpty {
            var built: [(ManeuverType, Double, String, Double, Double)] = []
            let count = min(3, route.steps.count)
            for idx in 0..<count {
                let step = route.steps[idx]
                let upcomingManeuver = (idx + 1 < route.steps.count) ? route.steps[idx + 1].maneuver : .arrive
                let upcomingStreet = (idx + 1 < route.steps.count) ? route.steps[idx + 1].streetName : route.destinationName
                built.append((upcomingManeuver, step.distanceMeters, upcomingStreet, route.totalDistanceMeters, route.totalDurationSeconds))
            }
            demoSamples = built
        } else {
            demoSamples = [
                (.turnRight, 50, "Đường Nguyễn Huệ", 2300, 360),
                (.turnRight, 20, "Đường Nguyễn Huệ", 2270, 355),
                (.turnLeft, 50, "Đường Lê Lợi", 1800, 300)
            ]
        }

        let delays: [TimeInterval] = [5, 13, 21]
        for (idx, sample) in demoSamples.enumerated() where idx < delays.count {
            let formatted = BandFormatter.formatNotification(
                maneuver: sample.0,
                distanceToTurnMeters: sample.1,
                streetName: sample.2,
                remainingDistanceMeters: sample.3,
                remainingSeconds: sample.4
            )
            BandNotifier.shared.sendScheduledDemoAlert(
                title: formatted.title,
                body: formatted.body,
                delaySeconds: delays[idx]
            )
        }
        statusMessage = "Đã hẹn 3 ngã rẽ (5s, 13s, 21s) — bấm khóa màn hình iPhone ngay để xem Mi Band 8 rung!"
    }

    func rerouteNow() async {
        guard let route = activeRoute, let currentLoc = userLocation else { return }
        statusMessage = "Đang tính lại đường..."
        lastRerouteDate = Date()

        do {
            let effectiveProvider = resolveEffectiveProvider()
            let updatedRoute = try await RoutingService.fetchRoute(
                origin: currentLoc.coordinate,
                destination: route.destinationCoordinate,
                destinationName: route.destinationName,
                provider: effectiveProvider,
                vehicle: vehicle,
                googleApiKey: googleApiKey
            )
            activeRoute = updatedRoute
            currentStepIndex = 0
            firedMilestones.removeAll()
            offRouteCount = 0
            recalculateMetrics(from: currentLoc)
            markPassedMilestones(currentDistance: distanceToCurrentTurn)
            sendCurrentTurnAlert()
            statusMessage = nil
        } catch {
            statusMessage = nil
            errorMessage = "Không tính lại được đường: \(error.localizedDescription)"
        }
    }

    // MARK: - Private Navigation Engine

    private func resolveEffectiveProvider() -> RoutingProvider {
        if provider == .googleRoutes && googleApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            statusMessage = "Chưa nhập Google API Key — đang tạm dùng OSRM miễn phí."
            return .osrm
        }
        return provider
    }

    private func startMusicWidgetBridge() {
        NowPlayingBridge.shared.start(
            onNextCommand: { [weak self] in
                Task { @MainActor in
                    self?.previewNextTurnOnBand()
                }
            },
            onPreviousCommand: { [weak self] in
                Task { @MainActor in
                    await self?.rerouteNow()
                }
            }
        )
        NowPlayingBridge.shared.update(title: previewMusicTitle, artist: previewMusicArtist)
    }

    private func previewNextTurnOnBand() {
        guard let route = activeRoute else { return }
        let previewIdx = min(currentStepIndex + 2, route.steps.count - 1)
        let isFinalDestination = currentStepIndex + 1 >= route.steps.count - 1
        let maneuver: ManeuverType = isFinalDestination ? .arrive : route.steps[previewIdx].maneuver
        let street: String = isFinalDestination ? route.destinationName : route.steps[previewIdx].streetName
        let dist: Double = route.steps[min(currentStepIndex + 1, route.steps.count - 1)].distanceMeters

        let formatted = BandFormatter.formatNotification(
            maneuver: maneuver,
            distanceToTurnMeters: dist,
            streetName: street,
            remainingDistanceMeters: remainingDistance,
            remainingSeconds: remainingSeconds
        )
        BandNotifier.shared.sendNavigationAlert(title: formatted.title, body: formatted.body)
    }

    private func handleLocationUpdate(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return }
        userLocation = location
        guard isNavigating, let route = activeRoute, !route.steps.isEmpty else { return }
        guard location.horizontalAccuracy <= 65 else { return }

        // Check off-route distance using point-to-segment distance along the route polyline
        if enableAutoReroute && Date().timeIntervalSince(lastRerouteDate) > 15 {
            let deviation = RouteGeometry.project(
                coordinate: location.coordinate,
                onto: route.polylineCoordinates
            ).perpendicularDistance
            if deviation > 55 {
                offRouteCount += 1
                if offRouteCount >= 2 {
                    offRouteCount = 0
                    Task {
                        await rerouteNow()
                    }
                    return
                }
            } else {
                offRouteCount = 0
            }
        }

        // Advance only after the rider has actually entered the next leg beyond the intersection.
        let currProj = RouteGeometry.project(
            coordinate: location.coordinate,
            onto: route.steps[currentStepIndex].coordinates
        )
        var newStepIndex = currentStepIndex

        if currentStepIndex + 1 < route.steps.count {
            let cand = RouteGeometry.project(
                coordinate: location.coordinate,
                onto: route.steps[currentStepIndex + 1].coordinates
            )
            let minEntry = min(7.0, max(3.0, cand.totalLength * 0.25))
            var headingBlocked = false
            if location.speed >= 2.5 && location.course >= 0 && currProj.distanceToEnd > 5.0 {
                if RouteGeometry.angularDifference(location.course, currProj.segmentBearing) <= 35.0
                    && RouteGeometry.angularDifference(location.course, cand.segmentBearing) >= 55.0 {
                    headingBlocked = true
                }
            }

            if !headingBlocked
                && cand.distanceFromStart >= minEntry
                && cand.perpendicularDistance <= 28.0
                && cand.perpendicularDistance <= currProj.perpendicularDistance + 4.0
                && (currProj.distanceToEnd <= 14.0 || cand.perpendicularDistance + 4.0 < currProj.perpendicularDistance) {
                newStepIndex = currentStepIndex + 1
            }

            var bestPerp = (newStepIndex == currentStepIndex + 1) ? cand.perpendicularDistance : currProj.perpendicularDistance
            let recoveryEnd = min(route.steps.count, currentStepIndex + 6)
            if currentStepIndex + 2 < recoveryEnd {
                for j in (currentStepIndex + 2)..<recoveryEnd {
                    let cj = RouteGeometry.project(
                        coordinate: location.coordinate,
                        onto: route.steps[j].coordinates
                    )
                    let mj = min(8.0, max(4.0, cj.totalLength * 0.30))
                    if cj.distanceFromStart >= mj
                        && cj.perpendicularDistance <= 22.0
                        && cj.perpendicularDistance + 8.0 < bestPerp {
                        newStepIndex = j
                        bestPerp = cj.perpendicularDistance
                    }
                }
            }
        }

        if newStepIndex != currentStepIndex {
            currentStepIndex = newStepIndex
            firedMilestones.removeAll()
        }

        recalculateMetrics(from: location)
        updateLivePreviewStrings()

        // Check arrival at final destination only when also near the end of remaining route distance.
        let distToDest = RouteGeometry.haversineDistance(
            from: location.coordinate,
            to: route.destinationCoordinate
        )
        if distToDest <= 18 && remainingDistance <= 35 {
            let arrival = BandFormatter.formatNotification(
                maneuver: .arrive,
                distanceToTurnMeters: distToDest,
                streetName: route.destinationName,
                remainingDistanceMeters: 0,
                remainingSeconds: 60
            )
            previewTitle = arrival.title
            previewBody = arrival.body
            BandNotifier.shared.sendNavigationAlert(title: arrival.title, body: arrival.body)
            isNavigating = false
            NowPlayingBridge.shared.stop()
            locationManager.allowsBackgroundLocationUpdates = false
            locationManager.showsBackgroundLocationIndicator = false
            statusMessage = "Đã tới \(route.destinationName)!"
            return
        }

        // Fire milestone notification up to 2 times per turn (50m and 20m).
        let isApproachingArrival = (currentStepIndex + 1 >= route.steps.count)
        let activeMilestones = isApproachingArrival ? [50] : milestones
        for milestone in activeMilestones {
            if distanceToCurrentTurn <= Double(milestone) + milestoneTriggerLeadMeters && !firedMilestones.contains(milestone) {
                markPassedMilestones(currentDistance: distanceToCurrentTurn, in: activeMilestones)
                sendCurrentTurnAlert()
                break
            }
        }

        // Update Music Control widget every ~10m change without vibrating
        if enableMusicWidget && (lastNowPlayingMeters < 0 || abs(distanceToCurrentTurn - lastNowPlayingMeters) >= 10) {
            lastNowPlayingMeters = distanceToCurrentTurn
            let stepTotal = max(1.0, route.steps[currentStepIndex].distanceMeters)
            let progress = 1.0 - (distanceToCurrentTurn / stepTotal)
            NowPlayingBridge.shared.update(title: previewMusicTitle, artist: previewMusicArtist, stepProgress: progress)
        }
    }

    private func recalculateMetrics(from location: CLLocation) {
        guard let route = activeRoute, currentStepIndex < route.steps.count else { return }
        let currentStep = route.steps[currentStepIndex]
        let projection = RouteGeometry.project(
            coordinate: location.coordinate,
            onto: currentStep.coordinates
        )
        distanceToCurrentTurn = projection.distanceToEnd

        var futureDist: Double = 0
        var futureTime: Double = 0
        if currentStepIndex + 1 < route.steps.count {
            for idx in (currentStepIndex + 1)..<route.steps.count {
                futureDist += route.steps[idx].distanceMeters
                futureTime += route.steps[idx].durationSeconds
            }
        }

        remainingDistance = distanceToCurrentTurn + futureDist
        let stepLength = max(1.0, currentStep.distanceMeters)
        let stepDuration = max(1.0, currentStep.durationSeconds)
        let speedEstimate = max(4.0, stepLength / stepDuration)
        remainingSeconds = (distanceToCurrentTurn / speedEstimate) + futureTime
    }

    private func markPassedMilestones(currentDistance: Double, in activeMilestones: [Int]? = nil) {
        let list = activeMilestones ?? milestones
        for m in list where Double(m) + milestoneTriggerLeadMeters >= currentDistance {
            firedMilestones.insert(m)
        }
    }

    private func sendCurrentTurnAlert(delaySeconds: TimeInterval = 0) {
        updateLivePreviewStrings()
        BandNotifier.shared.sendNavigationAlert(title: previewTitle, body: previewBody, delaySeconds: delaySeconds)
        if enableMusicWidget {
            lastNowPlayingMeters = distanceToCurrentTurn
            NowPlayingBridge.shared.update(title: previewMusicTitle, artist: previewMusicArtist)
        }
    }

    private func updateLivePreviewStrings() {
        guard let route = activeRoute, currentStepIndex < route.steps.count else { return }

        // While traveling along steps[currentStepIndex] toward endCoordinate,
        // the upcoming turn at endCoordinate is steps[currentStepIndex + 1], or arrival on the last leg.
        let upcomingManeuver: ManeuverType
        let upcomingStreet: String
        if currentStepIndex + 1 < route.steps.count {
            let nextStep = route.steps[currentStepIndex + 1]
            upcomingManeuver = nextStep.maneuver
            upcomingStreet = nextStep.streetName
        } else {
            upcomingManeuver = .arrive
            upcomingStreet = route.destinationName
        }

        let formatted = BandFormatter.formatNotification(
            maneuver: upcomingManeuver,
            distanceToTurnMeters: distanceToCurrentTurn,
            streetName: upcomingStreet,
            remainingDistanceMeters: remainingDistance,
            remainingSeconds: remainingSeconds
        )
        previewTitle = formatted.title
        previewBody = formatted.body

        let music = BandFormatter.formatNowPlaying(
            maneuver: upcomingManeuver,
            distanceToTurnMeters: distanceToCurrentTurn,
            streetName: upcomingStreet,
            remainingSeconds: remainingSeconds
        )
        previewMusicTitle = music.title
        previewMusicArtist = music.artist
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            self.handleLocationUpdate(latest)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                manager.startUpdatingLocation()
            }
        }
    }
}
