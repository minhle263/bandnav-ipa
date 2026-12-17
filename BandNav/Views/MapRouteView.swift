import SwiftUI
import UIKit
import MapKit

struct MapRouteView: UIViewRepresentable {
    let userLocation: CLLocation?
    let route: ActiveRoute?
    let isNavigating: Bool
    var onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onLongPressCoordinate: onLongPressCoordinate)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.showsCompass = true
        mapView.showsScale = true
        mapView.pointOfInterestFilter = .includingAll

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.5
        mapView.addGestureRecognizer(longPress)

        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onLongPressCoordinate = onLongPressCoordinate

        // Initial camera snap to user's location once before any route is loaded.
        if !coordinator.hasCenteredOnUser, let userLocation, route == nil {
            coordinator.hasCenteredOnUser = true
            let region = MKCoordinateRegion(
                center: userLocation.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
            )
            mapView.setRegion(region, animated: true)
        }

        // Update route overlay and destination pin only when the route changes.
        let routeFingerprint = "\(route?.destinationName ?? "")-\(route?.polylineCoordinates.count ?? 0)-\(Int(route?.totalDistanceMeters ?? 0))"
        if coordinator.lastRouteFingerprint != routeFingerprint {
            coordinator.lastRouteFingerprint = routeFingerprint
            mapView.removeOverlays(mapView.overlays)
            mapView.removeAnnotations(mapView.annotations.filter { !($0 is MKUserLocation) })

            if let route, !route.polylineCoordinates.isEmpty {
                let polyline = MKPolyline(
                    coordinates: route.polylineCoordinates,
                    count: route.polylineCoordinates.count
                )
                mapView.addOverlay(polyline)

                let pin = MKPointAnnotation()
                pin.coordinate = route.destinationCoordinate
                pin.title = route.destinationName
                mapView.addAnnotation(pin)

                if !isNavigating {
                    let padding = UIEdgeInsets(top: 140, left: 48, bottom: 260, right: 48)
                    mapView.setVisibleMapRect(polyline.boundingMapRect, edgePadding: padding, animated: true)
                }
            }
        }

        // Follow user while actively navigating.
        if isNavigating, let userLocation {
            let camera = MKMapCamera(
                lookingAtCenter: userLocation.coordinate,
                fromDistance: 650,
                pitch: 35,
                heading: userLocation.course >= 0 ? userLocation.course : mapView.camera.heading
            )
            mapView.setCamera(camera, animated: true)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var hasCenteredOnUser = false
        var lastRouteFingerprint = ""
        var onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)?

        init(onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)?) {
            self.onLongPressCoordinate = onLongPressCoordinate
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let mapView = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: mapView)
            let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
            onLongPressCoordinate?(coordinate)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = UIColor(red: 0.0, green: 0.749, blue: 0.647, alpha: 0.95)
                renderer.lineWidth = 6
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
