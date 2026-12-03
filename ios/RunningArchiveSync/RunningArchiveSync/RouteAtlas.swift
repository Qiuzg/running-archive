import Foundation
import MapKit

struct AtlasPoint: Hashable, Sendable {
    var x: Double
    var y: Double
    func squaredDistance(to p: Self) -> Double { (x-p.x)*(x-p.x) + (y-p.y)*(y-p.y) }
    func distance(to a: Self, _ b: Self) -> Double {
        let dx = b.x-a.x, dy = b.y-a.y, length = dx*dx + dy*dy
        let t = length > 0 ? min(1, max(0, ((x-a.x)*dx + (y-a.y)*dy)/length)) : 0
        return sqrt(squaredDistance(to: Self(x: a.x+t*dx, y: a.y+t*dy)))
    }
}
struct AtlasBounds: Equatable, Sendable {
    var minX: Double; var minY: Double; var maxX: Double; var maxY: Double
    init(points: [AtlasPoint]) {
        minX = points.map(\.x).min() ?? 0; maxX = points.map(\.x).max() ?? 0
        minY = points.map(\.y).min() ?? 0; maxY = points.map(\.y).max() ?? 0
    }
    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    func intersects(_ other: Self) -> Bool {
        minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY
    }
    func union(_ b: Self) -> Self {
        Self(minX: min(minX,b.minX), minY: min(minY,b.minY), maxX: max(maxX,b.maxX), maxY: max(maxY,b.maxY))
    }
}

struct AtlasGeometry {
    let revision = UUID()
    let lines: [[AtlasPoint]]
    let overviewLines: [[AtlasPoint]]
    let bounds: AtlasBounds
    let envelope: AtlasEnvelope?
    init(_ route: ArchiveRouteSummary) {
        // Cache summaries have at most 300 points. Reject malformed points without joining across them.
        var segments: [[GeoPoint]] = [], segment: [GeoPoint] = []
        var pathMeters = 0.0, largestGap = 0.0, allValid = true
        for pair in route.previewCoordinates {
            guard pair.count >= 2 else { allValid = false; if segment.count > 1 { segments.append(segment) }; segment = []; continue }
            let point = GeoPoint(latitude: pair[1], longitude: pair[0])
            guard point.valid, abs(point.latitude) < 85 else { allValid = false; if segment.count > 1 { segments.append(segment) }; segment = []; continue }
            if let previous = segment.last {
                let distance = previous.meters(to: point)
                pathMeters += distance; largestGap = max(largestGap, distance)
                if abs(point.longitude - previous.longitude) > 180 || distance > max(500, route.distanceKm * 1000 / 20) {
                    allValid = false
                    if segment.count > 1 { segments.append(segment) }; segment = []
                }
            }
            segment.append(point)
        }
        if segment.count > 1 { segments.append(segment) }
        lines = segments.map { points in
            let reduced: [GeoPoint]
            if points.count > 300 {
                reduced = (0..<300).map { points[Int((Double($0) * Double(points.count-1) / 299).rounded())] }
            } else { reduced = points }
            return mapDisplayCoordinates(reduced.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }).map {
                let point = MKMapPoint($0); return AtlasPoint(x: point.x, y: point.y)
            }
        }
        overviewLines = Self.overview(lines)
        bounds = AtlasBounds(points: lines.flatMap { $0 })
        if allValid, segments.count == 1, route.previewCoordinates.count >= 24,
           route.distanceKm.isFinite, route.distanceKm > 0, pathMeters >= 500,
           (0.90...1.10).contains(pathMeters / (route.distanceKm * 1000)),
           largestGap <= max(250, pathMeters / 20) {
            envelope = AtlasEnvelope(points: RouteMatcher.signature(route.previewCoordinates, count: 64), km: route.distanceKm)
        } else { envelope = nil }
    }
    // Drawing has its own budget; matching and hit testing retain the original preview.
    private static func overview(_ lines: [[AtlasPoint]]) -> [[AtlasPoint]] {
        let total = lines.reduce(0) { $0 + $1.count }
        guard total > 90 else { return lines }
        var remaining = 90, result: [[AtlasPoint]] = []
        for line in lines where remaining >= 2 {
            let count = min(remaining, max(2, line.count * 90 / total))
            if line.count <= count { result.append(line); remaining -= line.count }
            else {
                result.append((0..<count).map { line[Int((Double($0) * Double(line.count-1) / Double(count-1)).rounded())] })
                remaining -= count
            }
        }
        return result
    }
}

struct AtlasMapItem {
    struct Token: Equatable { let activityID: String; let geometryRevision: UUID }
    let token: Token
    let lines: [[AtlasPoint]]
    var pointCount: Int { lines.reduce(0) { $0 + $1.count } }
}
struct AtlasMapPlan {
    var base: [AtlasMapItem] = []
    var selected: [AtlasMapItem] = []
    var limited = false
}

/// Complete envelope, not transitive nearest-neighbour chaining. Every member stays within
/// the total group's bounds at each ordered distance sample, including direction and endpoints.
struct AtlasEnvelope {
    var lows: [GeoPoint]
    var highs: [GeoPoint]
    var minKm: Double
    var maxKm: Double
    init(points: [GeoPoint], km: Double) { lows = points; highs = points; minKm = km; maxKm = km }
    var start: GeoPoint { lows[0] }
    func union(_ other: Self) -> Self {
        var result = self
        result.minKm = min(minKm,other.minKm); result.maxKm = max(maxKm,other.maxKm)
        for i in lows.indices {
            result.lows[i] = GeoPoint(latitude: min(lows[i].latitude,other.lows[i].latitude), longitude: min(lows[i].longitude,other.lows[i].longitude))
            result.highs[i] = GeoPoint(latitude: max(highs[i].latitude,other.highs[i].latitude), longitude: max(highs[i].longitude,other.highs[i].longitude))
        }
        return result
    }
    func accepting(_ other: Self) -> Self? {
        guard lows.count == 64, other.lows.count == 64 else { return nil }
        let result = union(other)
        guard (result.maxKm - result.minKm) / result.maxKm <= 0.03 else { return nil }
        let distances = zip(result.lows,result.highs).map { $0.meters(to: $1) }
        guard distances[0] <= 50, distances[63] <= 50,
              distances.max()! <= 80, distances.reduce(0,+) / 64 <= 35 else { return nil }
        return result
    }
}

struct RouteAtlasEntry: Identifiable {
    let activity: ArchiveActivity
    let geometry: AtlasGeometry
    var id: String { activity.id }
}
struct RouteAtlasGroup: Identifiable {
    var id: String
    var members: [String]
    var drawingIDs: [String]
    var manual: Bool
    var bounds: AtlasBounds
}

struct AtlasSpatialIndex {
    struct Cell: Hashable { var x: Int; var y: Int }
    private var buckets: [Cell: Set<String>] = [:]
    private var wide: Set<String> = []
    private var bounds: [String: AtlasBounds] = [:]
    private static let size = 4096.0
    private static func cells(_ bounds: AtlasBounds) -> [Cell]? {
        guard [bounds.minX,bounds.maxX,bounds.minY,bounds.maxY].allSatisfy(\.isFinite),
              bounds.minX <= bounds.maxX, bounds.minY <= bounds.maxY,
              abs(bounds.minX) < 1e10, abs(bounds.maxX) < 1e10, abs(bounds.minY) < 1e10, abs(bounds.maxY) < 1e10 else { return nil }
        let x0 = Int(floor(bounds.minX/size)), x1 = Int(floor(bounds.maxX/size))
        let y0 = Int(floor(bounds.minY/size)), y1 = Int(floor(bounds.maxY/size))
        guard (Double(x1-x0)+1) * (Double(y1-y0)+1) <= 256 else { return nil }
        return (x0...x1).flatMap { x in (y0...y1).map { Cell(x: x,y: $0) } }
    }
    init(groups: [RouteAtlasGroup]) {
        for group in groups {
            bounds[group.id] = group.bounds
            if let cells = Self.cells(group.bounds) {
                for cell in cells { buckets[cell,default: []].insert(group.id) }
            } else { wide.insert(group.id) }
        }
    }
    func query(_ rect: AtlasBounds) -> Set<String> {
        let candidates: Set<String>
        if let cells = Self.cells(rect) { candidates = cells.reduce(into: wide) { $0.formUnion(buckets[$1] ?? []) } }
        else { candidates = Set(bounds.keys) }
        return Set(candidates.filter { bounds[$0]?.intersects(rect) == true })
    }
}
struct RouteAtlasSnapshot {
    var version = UUID()
    var entries: [String: RouteAtlasEntry]
    var groups: [RouteAtlasGroup]
    var groupByMember: [String: String]
    var groupsByID: [String: RouteAtlasGroup]
    var index: AtlasSpatialIndex
    var unavailableCount: Int
    var conflictingCorrections: Int
    var preparedGeometryCount: Int
    var comparisonCount: Int
    static let empty = RouteAtlasSnapshot(entries: [:], groups: [], groupByMember: [:], groupsByID: [:], index: AtlasSpatialIndex(groups: []), unavailableCount: 0, conflictingCorrections: 0, preparedGeometryCount: 0, comparisonCount: 0)
    func group(containing id: String?) -> RouteAtlasGroup? { id.flatMap { groupByMember[$0] }.flatMap { groupsByID[$0] } }
    /// Called off the main actor. Keep MapKit's live geometry within the old overview's
    /// 40 × 90-point budget, regardless of archive size or conservative grouping results.
    func mapPlan(in rect: AtlasBounds, selectedActivityID: String?) throws -> AtlasMapPlan {
        var plan = AtlasMapPlan()
        let selectedGroup = group(containing: selectedActivityID)
        var selectedIDs = selectedGroup?.drawingIDs ?? []
        if let id = selectedActivityID, let entry = entries[id] {
            let representative = selectedIDs.firstIndex {
                if $0 == id { return true }
                guard let a = entry.geometry.envelope, let b = entries[$0]?.geometry.envelope else { return false }
                return a.accepting(b) != nil
            }
            if let representative { selectedIDs.insert(selectedIDs.remove(at: representative), at: 0) }
        }
        var selectedPoints = 0
        for id in selectedIDs {
            try Task.checkCancellation()
            guard let entry = entries[id] else { continue }
            let item = AtlasMapItem(token: .init(activityID: id,geometryRevision: entry.geometry.revision),lines: entry.geometry.lines)
            guard plan.selected.count < 8, selectedPoints + item.pointCount <= 2400 else { plan.limited = true; break }
            plan.selected.append(item); selectedPoints += item.pointCount
        }
        let highlighted = Set(plan.selected.map { $0.token.activityID })
        let visible = index.query(rect)
        var points = 0
        for group in groups where visible.contains(group.id) {
            try Task.checkCancellation()
            for id in group.drawingIDs where !highlighted.contains(id) {
                guard let entry = entries[id], entry.geometry.bounds.intersects(rect) else { continue }
                let item = AtlasMapItem(token: .init(activityID: id,geometryRevision: entry.geometry.revision),lines: entry.geometry.overviewLines)
                guard plan.base.count < 40, points + item.pointCount <= 3600 else { plan.limited = true; return plan }
                plan.base.append(item); points += item.pointCount
            }
        }
        return plan
    }
    func hits(point: AtlasPoint, radius: Double) throws -> [String] {
        guard point.x.isFinite, point.y.isFinite, radius.isFinite, radius > 0 else { return [] }
        let rect = AtlasBounds(minX: point.x-radius, minY: point.y-radius, maxX: point.x+radius, maxY: point.y+radius)
        var results: [(String,Double)] = []
        for id in index.query(rect) {
            try Task.checkCancellation()
            guard let group = groupsByID[id] else { continue }
            var distance = Double.infinity
            for entryID in group.drawingIDs {
                guard let geometry = entries[entryID]?.geometry else { continue }
                // At close zoom the simplified overview chord can differ from the full preview.
                // Both are visible paths; either must open the same complete candidate history.
                for line in geometry.lines + geometry.overviewLines {
                    for i in 1..<line.count { distance = min(distance, point.distance(to: line[i-1],line[i])) }
                }
            }
            if distance <= radius { results.append((id,distance)) }
        }
        return results.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.0)
    }
}

actor RouteAtlasBuilder {
    private var cache: [String: (ArchiveRouteSummary,AtlasGeometry)] = [:]
    private struct StartCell: Hashable {
        var x: Int; var y: Int; var z: Int
        init(_ p: GeoPoint) {
            let lat = p.latitude * .pi/180, lon = p.longitude * .pi/180
            x = Int(floor(6371000*cos(lat)*cos(lon)/100)); y = Int(floor(6371000*cos(lat)*sin(lon)/100)); z = Int(floor(6371000*sin(lat)/100))
        }
        init(x: Int,y: Int,z: Int) { self.x=x; self.y=y; self.z=z }
        var neighbours: [Self] { (-1...1).flatMap { dx in (-1...1).flatMap { dy in (-1...1).map { Self(x:x+dx,y:y+dy,z:z+$0) } } } }
    }
    private struct Component {
        var ids: Set<String>
        var forbidden: Set<String>
        var envelope: AtlasEnvelope?
        var manual: Bool
    }
    func build(routes: [ArchiveRouteSummary], activities: [ArchiveActivity], overrides: [String:Bool]) throws -> RouteAtlasSnapshot {
        var routesByID: [String:ArchiveRouteSummary] = [:]
        for route in routes { routesByID[route.id] = route }
        var entries: [String:RouteAtlasEntry] = [:], prepared = 0
        for activity in activities {
            try Task.checkCancellation()
            guard let routeID = activity.routeId, let route = routesByID[routeID] else { continue }
            let geometry: AtlasGeometry
            if let saved = cache[routeID], saved.0.previewCoordinates == route.previewCoordinates, saved.0.distanceKm == route.distanceKm {
                geometry = saved.1
            } else { geometry = AtlasGeometry(route); cache[routeID] = (route,geometry); prepared += 1 }
            guard !geometry.lines.isEmpty else { continue }
            entries[activity.id] = RouteAtlasEntry(activity: activity, geometry: geometry)
        }
        cache = cache.filter { routesByID[$0.key] != nil }
        var exclusions: [String:Set<String>] = [:], includes: [(String,String)] = []
        for (pair,value) in overrides {
            let ids = pair.split(separator: "|").map(String.init)
            guard ids.count == 2, ids[0] != ids[1], entries[ids[0]] != nil, entries[ids[1]] != nil else { continue }
            if value { includes.append((ids[0],ids[1])) }
            else { exclusions[ids[0],default: []].insert(ids[1]); exclusions[ids[1],default: []].insert(ids[0]) }
        }
        let ids = entries.keys.sorted()
        var components: [String:Component] = [:], owners: [String:String] = [:], conflicts = 0
        for id in ids { components[id] = Component(ids: [id], forbidden: exclusions[id] ?? [], envelope: entries[id]!.geometry.envelope, manual: !(exclusions[id] ?? []).isEmpty); owners[id] = id }
        for pair in includes.sorted(by: { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }) {
            try Task.checkCancellation()
            let left = owners[pair.0]!, right = owners[pair.1]!
            guard left != right else { continue }
            let a = components[left]!, b = components[right]!
            guard a.forbidden.isDisjoint(with: b.ids), b.forbidden.isDisjoint(with: a.ids) else { conflicts += 1; continue }
            let root = min(left,right), merged = a.ids.union(b.ids)
            let envelope = a.envelope.flatMap { first in b.envelope.map { first.union($0) } }
            components.removeValue(forKey: left); components.removeValue(forKey: right)
            components[root] = Component(ids: merged, forbidden: a.forbidden.union(b.forbidden), envelope: envelope, manual: true)
            for id in merged { owners[id] = root }
        }
        var grouped: [Component] = [], buckets: [StartCell:[Int]] = [:], comparisons = 0
        // Establish manually separated groups before assigning any uncorrected run, even
        // when a new HealthKit UUID sorts before the corrected records.
        let orderedKeys = components.keys.sorted {
            if components[$0]!.manual != components[$1]!.manual { return components[$0]!.manual }
            return $0 < $1
        }
        for key in orderedKeys {
            try Task.checkCancellation()
            let component = components[key]!
            var found: Int?
            if let envelope = component.envelope {
                let cell = StartCell(envelope.start)
                let candidates = Set(cell.neighbours.flatMap { buckets[$0] ?? [] }).sorted()
                var matches: [(Int,AtlasEnvelope)] = []
                for i in candidates {
                    try Task.checkCancellation()
                    comparisons += 1
                    guard grouped[i].forbidden.isDisjoint(with: component.ids), component.forbidden.isDisjoint(with: grouped[i].ids),
                          let merged = grouped[i].envelope?.accepting(envelope) else { continue }
                    matches.append((i,merged))
                    // Two eligible groups are ambiguous (e.g. a manually separated parallel route).
                    if matches.count == 2 { break }
                }
                if matches.count == 1, let (i,merged) = matches.first {
                    grouped[i].ids.formUnion(component.ids); grouped[i].forbidden.formUnion(component.forbidden)
                    grouped[i].envelope = merged; grouped[i].manual = grouped[i].manual || component.manual
                    found = i
                }
                if found == nil { buckets[cell,default: []].append(grouped.count) }
            }
            if found == nil { grouped.append(component) }
        }
        var groups: [RouteAtlasGroup] = [], byMember: [String:String] = [:]
        for component in grouped {
            try Task.checkCancellation()
            let members = component.ids.sorted(), id = members[0]
            // A manually joined, geographically different course remains visible as its own line.
            var drawingIDs: [String] = [], displayEnvelopes: [AtlasEnvelope?] = []
            for member in members {
                try Task.checkCancellation()
                let geometry = entries[member]!.geometry
                if let envelope = geometry.envelope,
                   let i = displayEnvelopes.firstIndex(where: { $0?.accepting(envelope) != nil }) {
                    displayEnvelopes[i] = displayEnvelopes[i]!.accepting(envelope)
                } else { drawingIDs.append(member); displayEnvelopes.append(geometry.envelope) }
                byMember[member] = id
            }
            let bounds = drawingIDs.dropFirst().reduce(entries[drawingIDs[0]]!.geometry.bounds) { $0.union(entries[$1]!.geometry.bounds) }
            groups.append(RouteAtlasGroup(id: id, members: members.sorted { entries[$0]!.activity.date == entries[$1]!.activity.date ? $0 < $1 : entries[$0]!.activity.date > entries[$1]!.activity.date }, drawingIDs: drawingIDs, manual: component.manual, bounds: bounds))
        }
        groups.sort { entries[$0.members[0]]!.activity.date == entries[$1.members[0]]!.activity.date ? $0.id < $1.id : entries[$0.members[0]]!.activity.date > entries[$1.members[0]]!.activity.date }
        return RouteAtlasSnapshot(entries: entries, groups: groups, groupByMember: byMember, groupsByID: Dictionary(uniqueKeysWithValues: groups.map { ($0.id,$0) }), index: AtlasSpatialIndex(groups: groups), unavailableCount: Set(activities.map(\.id)).count-entries.count, conflictingCorrections: conflicts, preparedGeometryCount: prepared, comparisonCount: comparisons)
    }
}
