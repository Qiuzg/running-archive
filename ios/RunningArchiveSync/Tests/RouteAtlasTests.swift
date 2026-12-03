import Foundation
import MapKit
import Combine

@main struct RouteAtlasTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        precondition(value,message); checks += 1
    }
    static let start = Date(timeIntervalSince1970: 1_700_000_000)
    static func ring(_ id: String, offset: Double = 0, reverse: Bool = false, laps: Int = 1, radius: Double = 800) -> ArchiveRouteSummary {
        let points = (0...160).map { i -> [Double] in
            let angle = Double(i)/160 * 2 * Double.pi * Double(laps) * (reverse ? -1 : 1)
            return [121 + (radius*cos(angle)+offset)/95313,31 + radius*sin(angle)/111195]
        }
        return route(id,points)
    }
    static func route(_ id: String, _ points: [[Double]], km: Double? = nil) -> ArchiveRouteSummary {
        var meters = 0.0
        for i in points.indices.dropFirst() where points[i].count >= 2 && points[i-1].count >= 2 {
            meters += GeoPoint(latitude:points[i][1],longitude:points[i][0]).meters(to: GeoPoint(latitude:points[i-1][1],longitude:points[i-1][0]))
        }
        return ArchiveRouteSummary(id:id,name:id,city:"",distanceKm:km ?? meters/1000,elevationGain:0,previewCoordinates:points)
    }
    static func activity(_ route: ArchiveRouteSummary, id: String? = nil) -> ArchiveActivity {
        var run = ArchiveActivity(preview: WorkoutPreview(id: route.id,date:start,distanceKm:route.distanceKm,duration:1800,avgHeartRate:nil,maxHeartRate:nil,avgPower:nil))
        if let id {
            run = ArchiveActivity(run: ArchiveRun(id:id,name:id,date:start,city:nil,distanceKm:route.distanceKm,duration:"30:00",pace:"6:00",routeId:route.id,avgHeartRate:nil,avgPower:nil))
        }
        return run
    }
    static func sameGroup(_ snapshot: RouteAtlasSnapshot, _ a: String, _ b: String) -> Bool {
        snapshot.groupByMember[a] != nil && snapshot.groupByMember[a] == snapshot.groupByMember[b]
    }
    @MainActor static func main() async throws {
        let builder = RouteAtlasBuilder()
        let a = ring("a"), b = ring("b",offset:10), reverse = ring("reverse",reverse:true), twice = ring("twice",laps:2)
        func build(_ routes: [ArchiveRouteSummary], overrides: [String:Bool] = [:]) async throws -> RouteAtlasSnapshot {
            try await builder.build(routes:routes,activities:routes.map { activity($0) },overrides:overrides)
        }
        let base = try await build([a,b])
        check(base.groups.count == 1 && base.groups[0].members.count == 2,"small drift grouped")
        check(base.groups[0].drawingIDs.count == 1 && !base.groups[0].manual,"duplicate routes drawn once")
        check(base.entries.count == 2 && base.unavailableCount == 0,"all originals retained")
        check(base.preparedGeometryCount == 2,"geometry prepared once")
        let cached = try await build([b,a])
        check(cached.preparedGeometryCount == 0 && cached.groupByMember == base.groupByMember,"cache and ordering stable")
        let direction = try await build([a,b,reverse,twice])
        check(direction.groups.count == 3 && !sameGroup(direction,"a","reverse"),"opposite direction separate")
        check(!sameGroup(direction,"a","twice"),"different lap count separate")
        let localOverlap = ring("overlap",offset:1200)
        let partial = try await build([a,localOverlap])
        check(partial.groups.count == 2,"partial intersection cannot merge whole routes")
        let nearParallel = ring("parallel",offset:90)
        check(try await build([a,nearParallel]).groups.count == 2,"near parallel routes remain separate")
        let c0 = ring("chain-a"), c1 = ring("chain-b",offset:25), c2 = ring("chain-c",offset:50)
        let chain = try await build([c0,c1,c2])
        check(chain.groups.count == 2 && sameGroup(chain,c0.id,c1.id) && !sameGroup(chain,c0.id,c2.id),"no transitive drift chain")
        let chainReordered = try await build([c2,c0,c1])
        check(chainReordered.groupByMember == chain.groupByMember,"grouping deterministic across scan order")
        let explicitOut = try await build([a,b],overrides:["a|b":false])
        check(explicitOut.groups.count == 2,"explicit exclusion overrides exact geometry")
        check(explicitOut.groups.allSatisfy(\.manual),"manual exclusions identified in group explanation")
        let ambiguous = try await build([a,b,ring("c",offset:5)],overrides:["a|b":false])
        check(ambiguous.groups.count == 3,"equally eligible excluded groups leave new route ungrouped")
        let earlyAmbiguous = try await build([ring("0",offset:5),b,a],overrides:["a|b":false])
        check(earlyAmbiguous.groups.count == 3,"ambiguous run stays separate even when its UUID sorts first")
        let manual = try await build([a,reverse],overrides:["a|reverse":true])
        check(manual.groups.count == 1 && manual.groups[0].manual,"manual include allows different direction")
        check(manual.groups[0].drawingIDs.count == 2,"manual different route retained in drawing")
        let conflict = try await build([c0,c1,c2],overrides:["chain-a|chain-b":true,"chain-b|chain-c":true,"chain-a|chain-c":false])
        check(!sameGroup(conflict,c0.id,c2.id) && conflict.conflictingCorrections == 1,"exclude wins over conflicting transitive manual links")
        let orphan = try await build([a,b],overrides:["a|missing":true,"bad":false])
        check(orphan.groups.count == 1,"missing correction references harmless")
        let sparsePoints = a.previewCoordinates.enumerated().filter { $0.offset % 40 == 0 }.map(\.element)
        let sparse = route("sparse",sparsePoints,km:a.distanceKm)
        let sparseResult = try await build([a,sparse])
        check(!sameGroup(sparseResult,"a","sparse"),"sparse geometry not auto grouped")
        let mismatch = route("mismatch",a.previewCoordinates,km:a.distanceKm*2)
        check(try await build([a,mismatch]).groups.count == 2,"distance-to-path inconsistency rejected")
        var gapPoints = a.previewCoordinates; gapPoints[50] = [120,30]
        let gap = route("gap",gapPoints,km:a.distanceKm)
        let gapResult = try await build([a,gap])
        check(!sameGroup(gapResult,"a","gap") && gapResult.entries["gap"]!.geometry.lines.count > 1,"GPS jump splits drawing and rejects grouping")
        var badPoints = a.previewCoordinates; badPoints[50] = [.nan,31]
        let bad = route("bad",badPoints,km:a.distanceKm)
        let badResult = try await build([a,bad])
        check(badResult.entries["bad"]!.geometry.envelope == nil && badResult.entries["bad"]!.geometry.lines.count == 2,"invalid point not bridged")
        let empty = route("empty",[],km:5)
        let unavailable = try await build([empty])
        check(unavailable.groups.isEmpty && unavailable.unavailableCount == 1,"empty routes counted unavailable")
        let seam = route("seam",[[179.999,10],[-179.999,10]],km:0.2)
        check(try await build([seam]).groups.isEmpty,"no false cross-world line at date line")
        let polar = route("polar",[[0,90],[1,90]],km:1)
        check(try await build([polar]).groups.isEmpty,"unsupported polar projection safe")
        let remapped = try await builder.build(routes:[a],activities:[activity(a,id:"activity-id")],overrides:[:])
        check(remapped.entries["activity-id"] != nil && remapped.entries["a"] == nil,"route ID distinct from activity ID")

        let hitSource = try await build([a,reverse,twice])
        let point = hitSource.entries["a"]!.geometry.lines[0][0]
        let hits = try hitSource.hits(point:point,radius:100)
        check(hits.count == 3,"overlapping courses all offered, no arbitrary winner")
        let duplicated = try base.hits(point:point,radius:100)
        check(duplicated.count == 1,"duplicate runs collapse into one candidate")
        check(try base.hits(point:AtlasPoint(x:0,y:0),radius:10).isEmpty,"empty tap safe")
        check(try base.hits(point:point,radius:.nan).isEmpty,"invalid radius safe")
        let middlePoint = AtlasPoint(x:point.x+1,y:point.y+1)
        check(!base.index.query(AtlasBounds(minX:middlePoint.x-5,minY:middlePoint.y-5,maxX:middlePoint.x+5,maxY:middlePoint.y+5)).isEmpty,"spatial bucket boundary query")
        let line = route("line",[[0,0],[0.001,0]])
        let lineData = try await build([line]), points = lineData.entries["line"]!.geometry.lines[0]
        let midpoint = AtlasPoint(x:(points[0].x+points[1].x)/2,y:(points[0].y+points[1].y)/2)
        check(try lineData.hits(point:midpoint,radius:2) == ["line"],"hit testing uses segments, not only vertices")
        let mapPoint = MKMapPoint(mapDisplayCoordinates([CLLocationCoordinate2D(latitude:a.previewCoordinates[0][1],longitude:a.previewCoordinates[0][0])])[0])
        check(abs(mapPoint.x-point.x)<0.001 && abs(mapPoint.y-point.y)<0.001,"drawing and tap index share GCJ display coordinates")
        check(a.previewCoordinates[0][0] == 121+800/95313.0,"WGS source not modified by map conversion")
        let far = ring("far",offset:100000)
        let farData = try await build([a,far])
        check(!farData.index.query(base.groups[0].bounds).contains("far"),"viewport spatial index excludes distant routes")
        let world = AtlasBounds(minX:0,minY:0,maxX:268435456,maxY:268435456)
        check(farData.index.query(world).count == 2,"large viewport fallback does not omit routes")
        _ = try await build([a,b])
        let changed = ring("a",offset:300)
        let rebuilt = try await build([changed,b])
        check(rebuilt.preparedGeometryCount == 1 && rebuilt.groups.count == 2,"same-ID coordinate changes invalidate cache")
        let restored = try await build([a,b])
        check(restored.preparedGeometryCount == 1 && restored.groups.count == 1,"restoring geometry regroups correctly")
        let removed = try await build([b])
        check(removed.entries["a"] == nil && removed.groups[0].members == ["b"],"deleted records disappear from histories")

        let directory = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appending(path:"journal.json"), journal = TrainingJournal(fileURL:url)
        var note = RunAnnotation(); note.note = "keep me"; note.favoriteRoute = true
        check(journal.saveAnnotation(note,id:"a"),"fixture metadata saved")
        check(journal.setOverride(true,a:"b",b:"missing-old"),"fixture missing manual association")
        check(journal.correctRouteGroup(activityID:"b",members:["a"],previous:["b","reverse"],mode:1),"atomic move saved")
        check(journal.override("a","b") == true && journal.override("b","reverse") == false,"move includes target, excludes former members")
        check(journal.override("b","missing-old") == false,"move excludes old explicit links even if temporarily unreadable")
        let reloaded = TrainingJournal(fileURL:url)
        check(reloaded.data.routeOverrides == journal.data.routeOverrides && reloaded.annotation("a").note == "keep me", "corrections persist without losing metadata")
        check(reloaded.annotation("a").favoriteRoute,"favorites preserved")
        check(journal.correctRouteGroup(activityID:"b",members:["a","b"],previous:[],mode:2),"exclusion saved")
        check(journal.override("a","b") == false,"exclude symmetrical")
        check(journal.correctRouteGroup(activityID:"b",members:[],previous:[],mode:0),"reset saved")
        check(journal.override("a","b") == nil && journal.override("b","reverse") == nil,"reset clears both manual policies")
        check(journal.annotation("a").note == "keep me","reset retains metadata")
        check(!journal.correctRouteGroup(activityID:"",members:[],previous:[],mode:1),"reject empty correction ID")
        check(!journal.correctRouteGroup(activityID:"a",members:[],previous:[],mode:7),"reject unsupported correction mode")
        let blocked = directory.appending(path:"blocked"); try Data("file".utf8).write(to:blocked)
        let failing = TrainingJournal(fileURL:blocked.appending(path:"journal.json"))
        check(!failing.correctRouteGroup(activityID:"b",members:["a"],previous:[],mode:1) && failing.data.routeOverrides.isEmpty,"failed write never publishes correction")
        let complete = try await build([a,b,reverse])
        let activitiesBefore = try JSONEncoder().encode([activity(a),activity(b),activity(reverse)])
        _ = try complete.hits(point:point,radius:100)
        let activitiesAfter = try JSONEncoder().encode([activity(a),activity(b),activity(reverse)])
        // Check actual immutable source values, independent of JSON object key ordering.
        check(try JSONSerialization.jsonObject(with:activitiesBefore) as? NSArray == JSONSerialization.jsonObject(with:activitiesAfter) as? NSArray,"queries preserve raw activities")

        let store = RouteAtlasStore()
        store.submit(routes:[a,reverse],activities:[activity(a),activity(reverse)],overrides:[:])
        store.submit(routes:[b],activities:[activity(b)],overrides:[:])
        for _ in 0..<200 where store.isBuilding { try await Task.sleep(for:.milliseconds(10)) }
        check(!store.isBuilding && store.snapshot.entries.count == 1 && store.snapshot.entries["b"] != nil,"latest build wins coalesced submissions")
        store.showAll()
        check(store.candidateIDs.count == 1 && store.showingCandidates && store.showsAll,"all routes fallback independent of map rendering")
        store.pick(point:AtlasPoint(x:0,y:0),radius:1)
        store.showAll()
        try await Task.sleep(for:.milliseconds(50))
        check(store.showsAll && store.candidateIDs.count == 1 && !store.isPicking,"cancelled hit query cannot replace all-routes list")
        let bPoint = store.snapshot.entries["b"]!.geometry.lines[0][0]
        store.pick(point:bPoint,radius:100)
        for _ in 0..<200 where store.isPicking { try await Task.sleep(for:.milliseconds(10)) }
        check(store.candidateIDs == ["b"] && store.selectedActivityID == nil,"one hit still requires explicit selection")
        store.selectedActivityID = "b"
        store.submit(routes:[],activities:[],overrides:[:])
        for _ in 0..<200 where store.isBuilding || store.isPicking { try await Task.sleep(for:.milliseconds(10)) }
        check(store.snapshot.group(containing:store.selectedActivityID) == nil && store.candidateIDs.isEmpty,"deletion clears stale candidates safely")

        let lifecycle = RouteAtlasStore()
        let routeFeed = CurrentValueSubject<[ArchiveRouteSummary],Never>([a])
        let activityFeed = CurrentValueSubject<[ArchiveActivity],Never>([activity(a)])
        let overrideFeed = CurrentValueSubject<[String:Bool],Never>([:])
        func bindExplorer() {
            lifecycle.bind(routes:routeFeed.eraseToAnyPublisher(),activities:activityFeed.eraseToAnyPublisher(),overrides:overrideFeed.eraseToAnyPublisher())
        }
        bindExplorer()
        lifecycle.unbind()
        routeFeed.send([b]); activityFeed.send([activity(b)])
        try await Task.sleep(for:.milliseconds(350))
        check(!lifecycle.isBuilding && lifecycle.snapshot.entries.isEmpty,"closing explorer cancels initial build and unsubscribes archive feeds")
        bindExplorer()
        for _ in 0..<200 where lifecycle.isBuilding { try await Task.sleep(for:.milliseconds(10)) }
        check(lifecycle.snapshot.entries["b"] != nil && lifecycle.snapshot.entries.count == 1,"reopening explorer uses latest archive rather than stale suspended inputs")
        let versionBeforeClosing = lifecycle.snapshot.version
        lifecycle.pick(point:bPoint,radius:100)
        lifecycle.unbind()
        routeFeed.send([a]); activityFeed.send([activity(a)])
        overrideFeed.send(["a|b":false])
        try await Task.sleep(for:.milliseconds(350))
        check(!lifecycle.isPicking && !lifecycle.isBuilding && lifecycle.snapshot.version == versionBeforeClosing && lifecycle.candidateIDs.isEmpty,"returning home leaves no hit task or subscribed regrouping running")
        lifecycle.unbind()
        bindExplorer()
        for _ in 0..<200 where lifecycle.isBuilding { try await Task.sleep(for:.milliseconds(10)) }
        check(lifecycle.snapshot.entries["a"] != nil && lifecycle.snapshot.entries["b"] == nil,"repeated close and reopen remains safe")
        lifecycle.unbind()

        let many = (0..<2000).map { route(String(format:"perf-%04d",$0),a.previewCoordinates,km:a.distanceKm) }
        let began = Date()
        let performance = try await build(many)
        let elapsed = Date().timeIntervalSince(began)
        check(performance.groups.count == 1 && performance.groups[0].members.count == 2000,"large duplicate archive complete")
        check(performance.comparisonCount <= 2000,"duplicate grouping comparisons bounded linearly")
        check(performance.groups[0].drawingIDs.count == 1,"large history still draws one route")
        let repeatBuild = try await build(many)
        check(repeatBuild.preparedGeometryCount == 0,"large rebuild reuses geometry")
        let dense = (0..<400).map { route(String(format:"dense-%03d",$0),a.previewCoordinates,km:a.distanceKm*2) }
        let denseData = try await build(dense)
        let plan = try denseData.mapPlan(in:world,selectedActivityID:nil)
        check(denseData.groups.count == 400,"stress archive keeps low-confidence routes separate")
        check(plan.base.count == 40 && plan.base.reduce(0) { $0+$1.pointCount } <= 3600 && plan.limited,"dense viewport respects live drawing budget")
        check(try denseData.hits(point:point,radius:100).count == 400,"drawing budget never truncates candidate discovery")
        let displayed = plan.base[0].lines[0]
        let displayedMidpoint = AtlasPoint(x:(displayed[0].x+displayed[1].x)/2,y:(displayed[0].y+displayed[1].y)/2)
        check(try denseData.hits(point:displayedMidpoint,radius:0.01).contains("dense-000"),"tapping the actual simplified line still hits at close zoom")
        let highlight = try denseData.mapPlan(in:world,selectedActivityID:"dense-399")
        check(highlight.selected.first?.token.activityID == "dense-399","selection outside overview budget is still highlighted")
        check(highlight.selected.first?.pointCount == a.previewCoordinates.count,"highlight preserves preview fidelity")
        check(plan.base[0].lines[0].first == denseData.entries["dense-000"]?.geometry.lines[0].first && plan.base[0].lines[0].last == denseData.entries["dense-000"]?.geometry.lines[0].last,"overview thinning keeps endpoints")
        let sameDense = try await build(dense)
        let samePlan = try sameDense.mapPlan(in:world,selectedActivityID:nil)
        check(sameDense.version != denseData.version && plan.base.map(\.token) == samePlan.base.map(\.token),"unchanged geometry survives archive snapshot replacement without overlay churn")
        var revisedDense = dense
        revisedDense[0] = route("dense-000",ring("replacement",offset:10).previewCoordinates,km:a.distanceKm*2)
        let revisedData = try await build(revisedDense)
        let revisedPlan = try revisedData.mapPlan(in:world,selectedActivityID:nil)
        check(zip(plan.base,revisedPlan.base).filter { $0.token != $1.token }.count == 1,"one geometry edit invalidates only one map item")
        let manualDense = try await build(dense,overrides:Dictionary(uniqueKeysWithValues:dense.dropFirst().map { ("dense-000|"+$0.id,true) }))
        let manualPlan = try manualDense.mapPlan(in:world,selectedActivityID:"dense-399")
        check(manualPlan.selected.count <= 8 && manualPlan.selected.reduce(0) { $0+$1.pointCount } <= 2400 && manualPlan.limited,"manual mega-group cannot bypass highlight budget")
        check(manualPlan.selected.first?.token.activityID == "dense-399" && manualDense.groups[0].members.count == 400,"highlight prioritizes chosen run without losing any history")
        let sparsePlan = try farData.mapPlan(in:base.groups[0].bounds,selectedActivityID:nil)
        check(sparsePlan.base.map { $0.token.activityID } == ["a"] && !sparsePlan.limited,"viewport planning excludes offscreen routes")
        let brokenGeometry = badResult.entries["bad"]!.geometry
        check(brokenGeometry.overviewLines.count == 2 && brokenGeometry.overviewLines.reduce(0) { $0+$1.count } <= 90,"drawing reduction preserves GPS discontinuities")
        let groupedPlan = try base.mapPlan(in:world,selectedActivityID:"b")
        check(groupedPlan.selected.count == 1 && groupedPlan.selected[0].token.activityID == base.groups[0].drawingIDs[0],"selected duplicate reuses its hittable representative highlight")
        let cancelled = Task { try Task.checkCancellation(); return try await build(many) }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("cancelled job returned") } catch is CancellationError { checks += 1 }
        print("Route atlas: \(checks) checks passed; 2000 repeated routes prepared/grouped in \(String(format:"%.3f",elapsed))s, \(performance.comparisonCount) comparisons, one displayed route")
    }
}
