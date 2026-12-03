import MapKit
import SwiftUI

struct RouteAtlasMap: UIViewRepresentable {
    let snapshot: RouteAtlasSnapshot
    let selectedActivityID: String?
    let colorScheme: ColorScheme
    let focusRequest: Int
    var onPick: (AtlasPoint,Double) -> Void
    var onLimit: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(); map.delegate = context.coordinator
        map.mapType = .mutedStandard; map.pointOfInterestFilter = .excludingAll
        map.showsCompass = false; map.isRotateEnabled = false; map.isPitchEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        for gesture in [tap,doubleTap] { gesture.delegate = context.coordinator; gesture.cancelsTouchesInView = false; map.addGestureRecognizer(gesture) }
        tap.require(toFail: doubleTap)
        let defaults = UserDefaults.standard
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: defaults.object(forKey: "archiveMapLatitude") as? Double ?? 32.05,
            longitude: defaults.object(forKey: "archiveMapLongitude") as? Double ?? 118.78), span: MKCoordinateSpan(latitudeDelta: 0.18,longitudeDelta: 0.18)), animated: false)
        map.accessibilityLabel = "跑步路线地图，也可通过全部路线按钮浏览历史"
        return map
    }
    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.update(self, map: map)
    }
    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.stop()
        map.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        private struct Request: Equatable {
            let version: UUID
            let bounds: AtlasBounds
            let selection: String?
        }
        private var source: RouteAtlasMap?
        private var moving = false
        private var initialFocus = false
        private var focusRequest = 0
        private var focusedSelection: String?
        private var limitReached = false
        private var request: Request?
        private var generation = UUID()
        private var renderTask: Task<Void,Never>?
        private var installed: [String:([AtlasMapItem.Token],MKMultiPolyline)] = [:]
        private var paths: [String:(AtlasMapItem.Token,[MKPolyline])] = [:]

        func stop() { renderTask?.cancel(); renderTask = nil; request = nil; generation = UUID() }
        func update(_ source: RouteAtlasMap, map: MKMapView) {
            self.source = source
            let style: UIUserInterfaceStyle = source.colorScheme == .dark ? .dark : .light
            if map.overrideUserInterfaceStyle != style {
                map.overrideUserInterfaceStyle = style
                for (_, overlay) in installed.values {
                    if let renderer = map.renderer(for: overlay) as? MKMultiPolylineRenderer {
                        styleRenderer(renderer, overlay: overlay, map: map)
                        renderer.setNeedsDisplay()
                    }
                }
            }
            guard !moving else { return }
            focusIfNeeded(map)
            if !moving { schedule(map) }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) { /* MapKit retains its double-tap zoom. */ }
        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let map = gesture.view as? MKMapView, let source, !moving else { return }
            let point = MKMapPoint(map.convert(gesture.location(in: map), toCoordinateFrom: map))
            let tolerance = map.visibleMapRect.width / max(1,map.bounds.width) * 24
            source.onPick(AtlasPoint(x: point.x,y: point.y),tolerance)
        }
        private func focusIfNeeded(_ map: MKMapView) {
            guard let source else { return }
            let data = source.snapshot, selected = data.group(containing: source.selectedActivityID)
            let needsFocus = (!initialFocus && !data.groups.isEmpty) || focusRequest != source.focusRequest || (source.selectedActivityID != nil && focusedSelection != source.selectedActivityID)
            focusRequest = source.focusRequest; focusedSelection = source.selectedActivityID
            guard needsFocus, let group = selected ?? data.groups.first else { return }
            initialFocus = true
            let reference = source.selectedActivityID.flatMap { data.entries[$0] } ?? data.entries[group.members[0]]
            guard let bounds = reference?.geometry.bounds else { return }
            let center = MKMapPoint(x: (bounds.minX+bounds.maxX)/2,y: (bounds.minY+bounds.maxY)/2).coordinate
            let minimumSide = MKMapPointsPerMeterAtLatitude(center.latitude) * (selected == nil ? 14_000 : 300)
            let width = max(minimumSide,bounds.maxX-bounds.minX), height = max(minimumSide,bounds.maxY-bounds.minY)
            map.setVisibleMapRect(MKMapRect(x: (bounds.minX+bounds.maxX-width)/2,y: (bounds.minY+bounds.maxY-height)/2,width: width,height: height),
                edgePadding: UIEdgeInsets(top: 130,left: 35,bottom: selected == nil ? 240 : map.bounds.height * 0.5 + 25,right: 35), animated: map.window != nil)
            UserDefaults.standard.set(center.latitude,forKey: "archiveMapLatitude")
            UserDefaults.standard.set(center.longitude,forKey: "archiveMapLongitude")
        }
        private func schedule(_ map: MKMapView) {
            guard let source, !moving else { return }
            let rect = map.visibleMapRect, data = source.snapshot
            let next = Request(version: data.version, bounds: AtlasBounds(minX: rect.minX,minY: rect.minY,maxX: rect.maxX,maxY: rect.maxY), selection: source.selectedActivityID)
            guard next != request else { return }
            stop(); request = next
            let ticket = generation
            renderTask = Task { [weak self, weak map] in
                do {
                    // Region callbacks can arrive in bursts. Do no archive traversal or geometry
                    // allocation on the gesture path, and discard plans superseded by another pan.
                    try await Task.sleep(for: .milliseconds(120))
                    let worker = Task.detached(priority: .utility) { try data.mapPlan(in: next.bounds, selectedActivityID: next.selection) }
                    let plan = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    try Task.checkCancellation()
                    guard let self, let map, generation == ticket, !moving else { return }
                    apply(plan, to: map)
                } catch is CancellationError {} catch {
                    guard let self, generation == ticket else { return }
                    request = nil
                }
            }
        }
        private func apply(_ plan: AtlasMapPlan, to map: MKMapView) {
            let layers = [("base",plan.base),("selected",plan.selected)]
            var activePaths: Set<String> = []
            for (name,items) in layers {
                let tokens = items.map(\.token)
                for item in items { activePaths.insert(name + ":" + item.token.activityID) }
                guard installed[name]?.0 != tokens else { continue }
                if let old = installed.removeValue(forKey: name) { map.removeOverlay(old.1) }
                guard !items.isEmpty else { continue }
                var lines: [MKPolyline] = []
                for item in items {
                    let id = name + ":" + item.token.activityID
                    if paths[id]?.0 != item.token {
                        let reduced = item.lines.map { line in
                            var points = line.map { MKMapPoint(x: $0.x,y: $0.y) }
                            return MKPolyline(points: &points,count: points.count)
                        }
                        paths[id] = (item.token,reduced)
                    }
                    lines.append(contentsOf: paths[id]!.1)
                }
                // At most two MapKit renderers, with immutable per-route paths reused across
                // updates. Snapshot/version and viewport changes alone do not rebuild a layer.
                let overlay = MKMultiPolyline(lines); overlay.title = name
                installed[name] = (tokens,overlay)
                map.addOverlay(overlay,level: name == "selected" ? .aboveLabels : .aboveRoads)
            }
            paths = paths.filter { activePaths.contains($0.key) }
            if plan.limited != limitReached {
                limitReached = plan.limited
                source?.onLimit(plan.limited)
            }
        }
        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            moving = true
            stop()
        }
        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            moving = false
            focusIfNeeded(mapView)
            if !moving { schedule(mapView) }
        }
        private func styleRenderer(_ renderer: MKMultiPolylineRenderer, overlay: MKMultiPolyline, map: MKMapView) {
            renderer.strokeColor = overlay.title == "selected" ? UIColor.systemOrange : map.overrideUserInterfaceStyle == .dark
                ? UIColor(red: 0.40,green: 0.82,blue: 0.73,alpha: 0.96) : UIColor(red: 0.18,green: 0.68,blue: 0.65,alpha: 0.9)
            renderer.lineWidth = overlay.title == "selected" ? 4 : 1.8
            renderer.lineCap = .round; renderer.lineJoin = .round
        }
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let lines = overlay as? MKMultiPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKMultiPolylineRenderer(multiPolyline: lines)
            styleRenderer(renderer, overlay: lines, map: mapView)
            return renderer
        }
    }
}
