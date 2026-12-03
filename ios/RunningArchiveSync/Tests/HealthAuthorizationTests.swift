import Foundation

private actor AuthorizationProbe {
    private var active = 0
    private var maximum = 0
    private var order: [String] = []
    private var held: [String: CheckedContinuation<Void, Never>] = [:]

    func hold(_ id: String) async {
        active += 1; maximum = max(maximum, active); order.append(id)
        await withCheckedContinuation { held[id] = $0 }
        active -= 1
    }
    func note(_ id: String) { order.append(id) }
    func release(_ id: String) { held.removeValue(forKey: id)?.resume() }
    func started(_ id: String) -> Bool { held[id] != nil }
    func state() -> (maximum: Int, order: [String]) { (maximum, order) }
}

// The script appends these tests to the original private gate in one generated file.
private extension HealthAuthorizationGate {
    func currentRequestForTest() -> Task<Void, Error>? { tail }
}

@main @MainActor
struct HealthAuthorizationTests {
    static var checks = 0

    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        precondition(value(), message)
    }
    static func until(_ condition: @Sendable () async -> Bool) async {
        let deadline = Date.now.addingTimeInterval(5)
        while !(await condition()) {
            precondition(Date.now < deadline, "authorization test timed out")
            await Task.yield()
        }
    }

    static func main() async throws {
        let gate = HealthAuthorizationGate(), probe = AuthorizationProbe()
        let first = Task { try await gate.run { await probe.hold("first") } }
        await until { await probe.started("first") }
        let firstRequest = await gate.currentRequestForTest()

        let cancelled = Task { try await gate.run { await probe.hold("cancelled") } }
        await until { await gate.currentRequestForTest() != firstRequest }
        let cancelledRequest = await gate.currentRequestForTest()
        cancelled.cancel()

        let third = Task { try await gate.run { await probe.hold("third") } }
        await until { await gate.currentRequestForTest() != cancelledRequest }
        first.cancel()
        let waiting = await probe.state()
        check(waiting.order == ["first"], "caller cancellation cannot release an active system request")

        await probe.release("first")
        do {
            try await first.value
            preconditionFailure("active caller should observe cancellation after the system request completes")
        } catch is CancellationError { check(true, "active caller eventually observes cancellation") }
        do {
            try await cancelled.value
            preconditionFailure("cancelled queued request must not execute")
        } catch is CancellationError { check(true, "queued cancellation propagates") }

        await until { await probe.started("third") }
        await probe.release("third")
        try await third.value
        let final = await probe.state()
        check(final.maximum == 1, "system authorization requests never overlap")
        check(final.order == ["first", "third"], "a cancelled queued operation is skipped without blocking the next request")

        do {
            try await gate.run { throw CocoaError(.userCancelled) }
            preconditionFailure("authorization error must propagate")
        } catch is CocoaError { check(true, "system failure propagates") }
        try await gate.run { await probe.note("after-failure") }
        let recovered = await probe.state()
        check(recovered.order.last == "after-failure", "a failed request does not block subsequent authorization")

        let priorRequest = await gate.currentRequestForTest()
        let beforeEntry = Task { try await gate.run { await probe.hold("before-entry") } }
        beforeEntry.cancel()
        do {
            try await beforeEntry.value
            preconditionFailure("pre-cancelled authorization must not start")
        } catch is CancellationError { check(true, "pre-cancelled caller observes cancellation") }
        let after = await probe.state(), afterRequest = await gate.currentRequestForTest()
        check(!after.order.contains("before-entry") && afterRequest == priorRequest,
              "pre-cancelled caller neither enqueues nor starts a system request")
        print("PASS: \(checks) health authorization queue checks; no HealthKit requests")
    }
}
