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
    private let milestones = [300, 200, 100, 50, 30]
    private var firedMilestones: Set<Int> = []
    private var offRouteCount: Int = 0
    private var lastRerouteDate: Date = .distantPast
    private var lastNowPlayingMeters: Double = -1

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 5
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
                (.turnRight, 200, "Đường Nguyễn Huệ", 2300, 360),
                (.turnRight, 50, "Đường Nguyễn Huệ", 2150, 330),
                (.straight, 100, "Đường Lê Lợi", 1800, 300)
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
        userLocation = location
        guard isNavigating, let route = activeRoute, !route.steps.isEmpty else { return }

        // Check off-route distance against route polyline
        if enableAutoReroute && Date().timeIntervalSince(lastRerouteDate) > 15 {
            let deviation = minimumDistance(from: location, to: route.polylineCoordinates)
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

        // Check arrival at final destination
        let destLoc = CLLocation(latitude: route.destinationCoordinate.latitude, longitude: route.destinationCoordinate.longitude)
        let distToDest = location.distance(from: destLoc)
        if distToDest <= 25 {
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
            statusMessage = "Đã tới \(route.destinationName)!"
            return
        }

        // Check if current step is completed and advance
        let currentStep = route.steps[currentStepIndex]
        let stepEndLoc = CLLocation(latitude: currentStep.endCoordinate.latitude, longitude: currentStep.endCoordinate.longitude)
        let distToStepEnd = location.distance(from: stepEndLoc)

        if distToStepEnd <= 25 && currentStepIndex + 1 < route.steps.count {
            currentStepIndex += 1
            firedMilestones.removeAll()
            recalculateMetrics(from: location)
            markPassedMilestones(currentDistance: distanceToCurrentTurn)
            sendCurrentTurnAlert()
            return
        }

        recalculateMetrics(from: location)
        updateLivePreviewStrings()

        // Fire milestone notification once per threshold
        for milestone in milestones.sorted(by: >) {
            if distanceToCurrentTurn <= Double(milestone) && !firedMilestones.contains(milestone) {
                markPassedMilestones(currentDistance: distanceToCurrentTurn)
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
        let stepEnd = CLLocation(latitude: currentStep.endCoordinate.latitude, longitude: currentStep.endCoordinate.longitude)
        distanceToCurrentTurn = location.distance(from: stepEnd)

        var futureDist: Double = 0
        var futureTime: Double = 0
        if currentStepIndex + 1 < route.steps.count {
            for idx in (currentStepIndex + 1)..<route.steps.count {
                futureDist += route.steps[idx].distanceMeters
                futureTime += route.steps[idx].durationSeconds
            }
        }

        remainingDistance = distanceToCurrentTurn + futureDist
        let speedEstimate = max(4.0, currentStep.distanceMeters / max(1.0, currentStep.durationSeconds))
        remainingSeconds = (distanceToCurrentTurn / speedEstimate) + futureTime
    }

    private func markPassedMilestones(currentDistance: Double) {
        for m in milestones where Double(m) >= currentDistance {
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

    private func minimumDistance(from location: CLLocation, to coordinates: [CLLocationCoordinate2D]) -> Double {
        guard !coordinates.isEmpty else { return 0 }
        var best = Double.greatestFiniteMagnitude
        for coord in coordinates {
            let d = location.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
            if d < best { best = d }
        }
        return best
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
