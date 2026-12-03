import MapKit
import SwiftUI

/// Route preview or full-map view. Coordinates are stored WGS-84; only the
/// bounded display geometry is converted for the local map tiles.
struct ActivityHeroMap: UIViewRepresentable {
    let coordinates: [CLLocationCoordinate2D]
    let colorScheme: ColorScheme
    var bottomInset: CGFloat = 160
    var topInset: CGFloat = 90
    var isInteractive = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HeaderMapView {
        let map = HeaderMapView()
        map.delegate = context.coordinator
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        configuration.showsTraffic = false
        map.preferredConfiguration = configuration
        // A flat basemap keeps the route geometry easy to read.
        map.showsBuildings = false
        map.showsCompass = false
        map.showsScale = false
        map.showsTraffic = false
        map.isScrollEnabled = false
        map.isZoomEnabled = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.isUserInteractionEnabled = false
        map.isAccessibilityElement = true
        map.accessibilityLabel = "跑步路线，绿色为起点，红色为终点"
        map.accessibilityTraits = .image
        map.addSubview(map.routePreview)
        map.onSizeChange = { [weak coordinator = context.coordinator, weak map] in
            guard let map else { return }
            coordinator?.fitIfNeeded(on: map)
        }
        return map
    }

    func updateUIView(_ map: HeaderMapView, context: Context) {
        context.coordinator.update(coordinates: coordinates, colorScheme: colorScheme, bottomInset: bottomInset,
                                   topInset: topInset, isInteractive: isInteractive, on: map)
    }

    static func dismantleUIView(_ map: HeaderMapView, coordinator: Coordinator) {
        map.onSizeChange = nil
        map.delegate = nil
    }

    final class HeaderMapView: MKMapView {
        var onSizeChange: (() -> Void)?
        private var previousSize: CGSize = .zero
        let routePreview = RoutePreviewView()

        override func layoutSubviews() {
            super.layoutSubviews()
            routePreview.frame = bounds
            bringSubviewToFront(routePreview)
            guard bounds.size != previousSize else { return }
            previousSize = bounds.size
            onSizeChange?()
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        private var geometrySignature: Int?
        private var line: MKPolyline?
        private let backdrop = BackdropOverlay()
        private var hasBackdrop = false
        private var endpoints: [Endpoint] = []
        private var displayCoordinates: [CLLocationCoordinate2D] = []
        private var focusRect: MKMapRect?
        private var pendingFit = false
        private var fittedSize: CGSize = .zero
        private var bottomInset: CGFloat = 160
        private var topInset: CGFloat = 90
        private var isInteractive: Bool?
        private var appearance: UIUserInterfaceStyle = .unspecified

        func update(coordinates: [CLLocationCoordinate2D], colorScheme: ColorScheme, bottomInset: CGFloat,
                    topInset: CGFloat, isInteractive: Bool, on map: HeaderMapView) {
            if self.isInteractive != isInteractive {
                self.isInteractive = isInteractive
                map.isUserInteractionEnabled = isInteractive
                map.isScrollEnabled = isInteractive
                map.isZoomEnabled = isInteractive
                // Preview and expanded map both stay top-down and north-up.
                map.isPitchEnabled = false
                map.isRotateEnabled = false
                map.isAccessibilityElement = !isInteractive
                map.accessibilityTraits = isInteractive ? [] : .image
                map.routePreview.isHidden = isInteractive
                if let line {
                    if isInteractive { map.addOverlay(line, level: .aboveLabels) }
                    else { map.removeOverlay(line) }
                }
                map.removeAnnotations(endpoints)
                if isInteractive { map.addAnnotations(endpoints) }
                map.gestureRecognizers?.forEach { $0.cancelsTouchesInView = false }
                pendingFit = true
                if !isInteractive && !hasBackdrop {
                    map.addOverlay(backdrop, level: .aboveLabels)
                    hasBackdrop = true
                } else if isInteractive && hasBackdrop {
                    map.removeOverlay(backdrop)
                    hasBackdrop = false
                }
            }
            let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
            if appearance != style {
                appearance = style
                map.overrideUserInterfaceStyle = style
                if let renderer = map.renderer(for: backdrop) as? BackdropRenderer {
                    renderer.color = backdropColor
                    renderer.setNeedsDisplay()
                }
                if let line, let renderer = map.renderer(for: line) as? MKPolylineRenderer {
                    renderer.strokeColor = routeColor
                    renderer.setNeedsDisplay()
                }
                redrawPreview(on: map)
            }
            let inset = bottomInset.isFinite ? max(0, bottomInset) : 160
            if self.bottomInset != inset {
                self.bottomInset = inset
                pendingFit = true
            }
            let top = topInset.isFinite ? max(0, topInset) : 90
            if self.topInset != top {
                self.topInset = top
                pendingFit = true
            }

            // Include every raw coordinate, not just count/start/end. A corrected
            // route with the same endpoints must invalidate the displayed line.
            var hasher = Hasher()
            hasher.combine(coordinates.count)
            for point in coordinates {
                hasher.combine(point.latitude.bitPattern)
                hasher.combine(point.longitude.bitPattern)
            }
            let signature = hasher.finalize()
            if geometrySignature != signature {
                geometrySignature = signature
                replaceGeometry(coordinates, on: map)
            }
            fitIfNeeded(on: map)
        }

        private func replaceGeometry(_ raw: [CLLocationCoordinate2D], on map: MKMapView) {
            if let line { map.removeOverlay(line) }
            map.removeAnnotations(endpoints)
            line = nil
            endpoints = []
            displayCoordinates = []
            focusRect = nil
            (map as? HeaderMapView)?.routePreview.update(points: [], color: routeColor)
            let valid = raw.filter { CLLocationCoordinate2DIsValid($0) && $0.latitude.isFinite && $0.longitude.isFinite }
            guard let first = valid.first else { return }
            let limit = 900
            let sampled: [CLLocationCoordinate2D]
            if valid.count > limit {
                let step = Double(valid.count - 1) / Double(limit - 1)
                sampled = (0..<limit).map { valid[Int((Double($0) * step).rounded())] }
            } else {
                sampled = valid
            }
            let display = sampled.map(mapDisplayCoordinate)
            displayCoordinates = display
            let start = display[0]
            if display.count > 1 {
                let newLine = MKPolyline(coordinates: display, count: display.count)
                line = newLine
                // Keep the route clear above the muted basemap and its labels.
                if isInteractive == true { map.addOverlay(newLine, level: .aboveLabels) }
                focusRect = paddedMinimumRect(newLine.boundingMapRect, latitude: first.latitude)
            } else {
                focusRect = paddedMinimumRect(MKMapRect(origin: MKMapPoint(start), size: MKMapSize(width: 0, height: 0)), latitude: first.latitude)
            }
            endpoints = [Endpoint(coordinate: start, isStart: true)]
            if let end = display.last, display.count > 1 { endpoints.append(Endpoint(coordinate: end, isStart: false)) }
            if isInteractive == true { map.addAnnotations(endpoints) }
            pendingFit = true
        }

        private func paddedMinimumRect(_ rect: MKMapRect, latitude: Double) -> MKMapRect {
            // Keep a single point or a nearly straight route legible without
            // changing the underlying path or creating a false distance.
            let minimum = max(1, MKMapPointsPerMeterAtLatitude(latitude) * 100)
            let width = max(minimum, rect.size.width)
            let height = max(minimum, rect.size.height)
            return MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        }

        func fitIfNeeded(on map: HeaderMapView) {
            let size = map.bounds.size
            guard size.width > 0, size.height > 0, let rect = focusRect,
                  pendingFit || fittedSize != size else { return }
            // The route occupies the area above the title overlay. Real size
            // changes (rotation / Dynamic Type header height) refit once;
            // ordinary SwiftUI updates and appearance changes do not.
            let top = min(topInset, size.height * 0.24)
            let bottom = min(bottomInset, max(0, size.height - top - 100))
            pendingFit = false
            fittedSize = size
            let padding = UIEdgeInsets(top: top, left: 30, bottom: bottom, right: 30)
            map.setVisibleMapRect(rect, edgePadding: padding, animated: false)
            // A corrected route can have the same camera; MapKit may then
            // omit regionDidChange, so populate the preview immediately too.
            redrawPreview(on: map)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            redrawPreview(on: mapView)
        }

        private func redrawPreview(on map: MKMapView) {
            guard isInteractive == false, let map = map as? HeaderMapView else { return }
            let points = displayCoordinates.map { map.convert($0, toPointTo: map) }
            guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
            // MapKit's raised building geometry can occlude even aboveLabels
            // overlays. Project the bounded static preview above the basemap;
            // the interactive sheet still uses native geographic overlays.
            map.routePreview.update(points: points, color: routeColor)
        }

        private var routeColor: UIColor {
            appearance == .dark
                ? UIColor(red: 1, green: 0.76, blue: 0.31, alpha: 1)
                : UIColor(red: 0.77, green: 0.37, blue: 0.08, alpha: 1)
        }

        private var backdropColor: UIColor {
            appearance == .dark
                ? UIColor(red: 0.22, green: 0.29, blue: 0.37, alpha: 0.65)
                : UIColor(red: 0.88, green: 0.91, blue: 0.93, alpha: 0.50)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is BackdropOverlay {
                let renderer = BackdropRenderer(overlay: overlay)
                renderer.color = backdropColor
                return renderer
            }
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = routeColor
            renderer.lineWidth = 4.5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let endpoint = annotation as? Endpoint else { return nil }
            let identifier = endpoint.isStart ? "activity.route.start" : "activity.route.end"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKAnnotationView(annotation: endpoint, reuseIdentifier: identifier)
            view.annotation = endpoint
            // At a closed-loop endpoint both annotations stay at their real
            // coordinates: a larger green start remains visible around red.
            let side: CGFloat = endpoint.isStart ? 22 : 12
            view.frame = CGRect(x: 0, y: 0, width: side, height: side)
            view.backgroundColor = endpoint.isStart ? .systemGreen : .systemRed
            view.layer.cornerRadius = side / 2
            view.layer.borderWidth = 2
            view.layer.borderColor = UIColor.white.cgColor
            view.collisionMode = .none
            view.zPriority = endpoint.isStart ? .defaultUnselected : .max
            view.selectedZPriority = view.zPriority
            view.clusteringIdentifier = nil
            view.canShowCallout = false
            view.displayPriority = .required
            view.isAccessibilityElement = false
            return view
        }
    }

    final class RoutePreviewView: UIView {
        private let routeLayer = CAShapeLayer()
        private let startLayer = CAShapeLayer()
        private let finishLayer = CAShapeLayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
            routeLayer.fillColor = UIColor.clear.cgColor
            routeLayer.lineWidth = 4.5
            routeLayer.lineCap = .round
            routeLayer.lineJoin = .round
            layer.addSublayer(routeLayer)
            for marker in [startLayer, finishLayer] {
                marker.strokeColor = UIColor.white.cgColor
                marker.lineWidth = 2
                layer.addSublayer(marker)
            }
            startLayer.fillColor = UIColor.systemGreen.cgColor
            finishLayer.fillColor = UIColor.systemRed.cgColor
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func update(points: [CGPoint], color: UIColor) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            routeLayer.strokeColor = color.cgColor
            guard let first = points.first, let last = points.last else {
                routeLayer.path = nil
                startLayer.path = nil
                finishLayer.path = nil
                return
            }
            let path = UIBezierPath()
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            routeLayer.path = path.cgPath
            startLayer.path = UIBezierPath(ovalIn: CGRect(x: first.x - 11, y: first.y - 11, width: 22, height: 22)).cgPath
            finishLayer.path = UIBezierPath(ovalIn: CGRect(x: last.x - 6, y: last.y - 6, width: 12, height: 12)).cgPath
        }
    }

    /// One inexpensive fill over the basemap, below the route and endpoint
    /// annotations. It softens road labels without covering MapKit's controls.
    final class BackdropOverlay: NSObject, MKOverlay {
        let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let boundingMapRect = MKMapRect.world
    }

    final class BackdropRenderer: MKOverlayRenderer {
        var color: UIColor = .clear

        override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
            context.setFillColor(color.cgColor)
            context.fill(rect(for: mapRect))
        }
    }

    final class Endpoint: NSObject, MKAnnotation {
        let coordinate: CLLocationCoordinate2D
        let isStart: Bool
        var title: String? { isStart ? "起点" : "终点" }
        init(coordinate: CLLocationCoordinate2D, isStart: Bool) {
            self.coordinate = coordinate
            self.isStart = isStart
        }
    }
}
