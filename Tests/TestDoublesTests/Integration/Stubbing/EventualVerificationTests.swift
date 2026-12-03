import IssueReporting
import Testing
@testable import TestDoubles

protocol EventualVerificationService: Sendable {
    func value(for id: Int) -> String
    func notify(_ value: Int)
    func load(_ id: Int) async -> String
    func makeReference() -> EventualVerificationReference
    var count: Int { get set }
}

final class EventualVerificationReference: @unchecked Sendable {}

struct RealEventualVerificationService: EventualVerificationService {
    func value(for id: Int) -> String { "\(id)" }
    func notify(_ value: Int) {}
    func load(_ id: Int) async -> String { "\(id)" }
    func makeReference() -> EventualVerificationReference { EventualVerificationReference() }
    var count: Int {
        get { 0 }
        set {}
    }
}

protocol ManualEventualVerificationService: Sendable {
    func notify(_ value: Int)
}

struct ManualEventualVerificationServiceStub: ManualEventualVerificationService, ManualStubConformer,
    @unchecked Sendable
{
    let stub: ManualStub<Self>

    func notify(_ value: Int) {
        stub.notify(value)
    }
}

private actor EventualVerificationGate {
    private var started = false
    private var released = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func suspend() async {
        started = true
        guard released == false else { return }
        await withCheckedContinuation { continuation in
            if released {
                continuation.resume()
            } else {
                releaseContinuation = continuation
            }
        }
    }

    func waitUntilStarted(within timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while started == false {
            guard clock.now < deadline else { return false }
            await Task.yield()
        }
        return true
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

@Suite struct EventualVerificationTests {
    @Test func waitsForALateSynchronousCall() async throws {
        let stub = try Stub<any EventualVerificationService>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()
        let service: any EventualVerificationService = stub()

        let invocation = Task {
            try await Task.sleep(for: .milliseconds(10))
            service.notify(42)
        }

        await stub.verify(within: .seconds(60)) { $0.notify(Match.equal(42)) }
        try await invocation.value
    }

    @Test func waitsUntilTheLowerBoundIsReached() async throws {
        let stub = try Stub<any EventualVerificationService>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()
        let service: any EventualVerificationService = stub()

        let invocations = Task {
            try await Task.sleep(for: .milliseconds(10))
            service.notify(1)
            service.notify(2)
        }

        await stub.verify(2..., within: .seconds(60)) { $0.notify(Match.any()) }
        try await invocations.value
    }

    @Test func waitsForAnAsyncRequirement() async throws {
        let stub = try Stub<any EventualVerificationService>()
        await stub.when { await $0.load(Match.any()) }.thenReturn("loaded")
        let service: any EventualVerificationService = stub()

        let invocation = Task {
            try await Task.sleep(for: .milliseconds(10))
            _ = await service.load(7)
        }

        await stub.verify(within: .seconds(60)) { await $0.load(Match.equal(7)) }
        try await invocation.value
    }

    @MainActor
    @Test func timeoutReportsAtTheCallerAndDoesNotRetainItsWaiter() async throws {
        let stub = try Stub<any EventualVerificationService>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()
        let expectedLine = UInt(#line + 2)
        await expectReportsIssue {
            await stub.verify(within: .milliseconds(1)) { $0.notify(Match.any()) }
        } matching: { issue in
            issue.description.contains("expected at least 1 call within")
                && issue.description.contains("got 0")
                && String(describing: issue.fileID) == String(describing: #fileID)
                && String(describing: issue.filePath) == String(describing: #filePath)
                && issue.line == expectedLine
                && issue.column > 0
        }

        let service: any EventualVerificationService = stub()
        service.notify(1)
        await stub.verify(within: .seconds(60)) { $0.notify(Match.equal(1)) }
    }

    @Test func manualStubHasEventualVerificationParity() async throws {
        let stub = ManualStub<ManualEventualVerificationServiceStub>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()
        let service: any ManualEventualVerificationService = stub()

        let invocation = Task {
            try await Task.sleep(for: .milliseconds(10))
            service.notify(9)
        }

        await stub.verify(within: .seconds(60)) { $0.notify(Match.equal(9)) }
        try await invocation.value
    }

    @Test func captorCommitsExactlyOnceAfterThresholdSuccess() async throws {
        let stub = try Stub<any EventualVerificationService>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()
        let service: any EventualVerificationService = stub()
        let values = Match.Capture<Int>()

        let invocations = Task {
            try await Task.sleep(for: .milliseconds(10))
            service.notify(1)
            service.notify(2)
        }

        await stub.verify(2..., within: .seconds(60)) {
            $0.notify(values.capture())
        }
        try await invocations.value
        #expect(values.values == [1, 2])
    }

    @Test func clockAndCallObservingTheSameInvocationCommitOneCapture() async {
        struct DeadlineClock: StubClock {
            func sleep(for duration: Duration) async {
                // Return normally when the waiter wins. This lets the deadline
                // task finish its final count, as when sleep has already expired.
                try? await Task.sleep(for: duration)
            }
        }

        let stub = CompiledStub<ManualEventualVerificationServiceStub>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()
        stub().notify(42)
        let values = Match.Capture<Int>()

        await stub.verify(within: .seconds(60), using: DeadlineClock()) {
            $0.notify(values.capture())
        }

        #expect(values.values == [42])
    }

    @MainActor
    @Test(.timeLimit(.minutes(2)))
    func suspendedAsyncCaptureDoesNotCaptureAnotherTasksNormalCall() async throws {
        let stub = try Stub<any EventualVerificationService>()
        stub.when { $0.value(for: Match.any()) }.thenReturn("configured")
        let gate = EventualVerificationGate()

        let configuration = Task { @MainActor in
            await stub.when {
                await gate.suspend()
                return await $0.load(Match.any())
            }.thenReturn("loaded")
        }

        guard await gate.waitUntilStarted(within: .seconds(60)) else {
            await gate.release()
            configuration.cancel()
            _ = await configuration.value
            Issue.record("The suspended recording closure did not start within 60 seconds.")
            return
        }
        let service: any EventualVerificationService = stub()
        #expect(service.value(for: 42) == "configured")
        await gate.release()
        _ = await configuration.value

        stub.verify(.exactly(1)) { $0.value(for: Match.equal(42)) }
        await stub.verify(.never) { await $0.load(Match.any()) }
    }

    @MainActor
    @Test func cancellationRemovesTheWaiterWithoutReporting() async throws {
        let stub = try Stub<any EventualVerificationService>()
        stub.when { $0.notify(Match.any()) }.thenDoNothing()

        let verification = Task { @MainActor in
            await stub.verify(within: .seconds(60)) { $0.notify(Match.any()) }
        }
        await Task.yield()
        verification.cancel()

        await expectReportsIssue {
            await verification.value
            reportIssue("cancellation-completed-quietly")
        } matching: {
            $0.description.contains("cancellation-completed-quietly")
        }

        let service: any EventualVerificationService = stub()
        service.notify(3)
        await stub.verify(within: .seconds(60)) { $0.notify(Match.equal(3)) }
    }

    @Test func placeholderAndSetterOverloadsWaitForCalls() async throws {
        let stub = try Stub<any EventualVerificationService>()
        let placeholder = EventualVerificationReference()
        stub.when(returning: placeholder) { $0.makeReference() }.thenReturn(placeholder)
        stub.when { $0.count = Match.any() }.thenDoNothing()
        var service: any EventualVerificationService = stub()

        let invocations = Task {
            try await Task.sleep(for: .milliseconds(10))
            _ = service.makeReference()
            service.count = 4
        }

        await stub.verify(within: .seconds(60), returning: placeholder) {
            $0.makeReference()
        }
        await stub.verify(within: .seconds(60)) { $0.count = Match.equal(4) }
        try await invocations.value
    }
}
