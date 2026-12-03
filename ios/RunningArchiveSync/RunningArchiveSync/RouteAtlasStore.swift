import Combine
import Foundation

@MainActor
final class RouteAtlasStore: ObservableObject {
    @Published private(set) var snapshot = RouteAtlasSnapshot.empty
    @Published private(set) var candidateIDs: [String] = []
    @Published private(set) var isBuilding = false
    @Published private(set) var isPicking = false
    @Published private(set) var message: String?
    @Published private(set) var navigationReset = UUID()
    @Published var showingCandidates = false
    @Published var selectedActivityID: String?
    @Published var visibleLimitReached = false
    private let builder = RouteAtlasBuilder()
    private var buildTask: Task<Void,Never>?
    private var hitTask: Task<Void,Never>?
    private var subscription: AnyCancellable?
    private var generation = UUID()
    private var pickGeneration = UUID()
    private var lastPick: (AtlasPoint,Double)?
    private var allRoutes = false

    var showsAll: Bool { allRoutes }
    func bind(routes: AnyPublisher<[ArchiveRouteSummary],Never>, activities: AnyPublisher<[ArchiveActivity],Never>, overrides: AnyPublisher<[String:Bool],Never>) {
        guard subscription == nil else { return }
        subscription = Publishers.CombineLatest3(routes,activities,overrides.removeDuplicates())
            .sink { [weak self] in self?.submit(routes: $0.0, activities: $0.1, overrides: $0.2) }
    }
    func unbind() {
        subscription?.cancel(); subscription = nil
        buildTask?.cancel(); buildTask = nil
        hitTask?.cancel(); hitTask = nil
        generation = UUID(); pickGeneration = UUID()
        isBuilding = false; isPicking = false
    }
    func submit(routes: [ArchiveRouteSummary], activities: [ArchiveActivity], overrides: [String:Bool]) {
        buildTask?.cancel(); hitTask?.cancel()
        generation = UUID(); pickGeneration = UUID()
        let request = generation, builder = builder
        isBuilding = true; isPicking = false
        buildTask = Task { [weak self] in
            do {
                // Progressive route scans are coalesced, and cancelled builds never publish old memberships.
                try await Task.sleep(for: .milliseconds(250))
                let result = try await builder.build(routes: routes, activities: activities, overrides: overrides)
                try Task.checkCancellation()
                guard let self, generation == request else { return }
                snapshot = result; isBuilding = false; message = nil
                if allRoutes { candidateIDs = result.groups.map(\.id) }
                else if showingCandidates, let lastPick { pick(point: lastPick.0, radius: lastPick.1, resetSelection: false) }
            } catch is CancellationError {} catch {
                guard let self, generation == request else { return }
                isBuilding = false; message = "路线索引未更新，请重新打开档案重试。"
            }
        }
    }
    func showAll() {
        hitTask?.cancel(); pickGeneration = UUID(); isPicking = false
        navigationReset = UUID()
        allRoutes = true; lastPick = nil; candidateIDs = snapshot.groups.map(\.id)
        selectedActivityID = nil; showingCandidates = true
    }
    func pick(point: AtlasPoint, radius: Double, resetSelection: Bool = true) {
        hitTask?.cancel(); pickGeneration = UUID()
        let request = pickGeneration, data = snapshot
        allRoutes = false; lastPick = (point,radius); isPicking = true
        if resetSelection { navigationReset = UUID(); selectedActivityID = nil; candidateIDs = [] }
        showingCandidates = true
        hitTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { try data.hits(point: point, radius: radius) }
            do {
                let ids = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                guard let self, pickGeneration == request, snapshot.version == data.version else { return }
                candidateIDs = ids; isPicking = false
            } catch {
                guard let self, pickGeneration == request else { return }
                isPicking = false
            }
        }
    }
    deinit { buildTask?.cancel(); hitTask?.cancel() }
}
