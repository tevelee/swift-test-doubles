import IssueReporting
@_spi(Testing) import TestDoubles
import TestDoublesTesting
import Testing

// Internal, not private: optimized runtime-stub tests must keep this
// conformance on the dynamic witness path.
protocol ScopedTestDoubleProbe {
    func track(_ value: Int)
}

private protocol ScopedQueuedTestDoubleProbe {
    func nextValue() -> Int
}

private protocol ScopedSuspendedTestDoubleProbe {
    func load() async -> Int
}

struct ScopedTestDoubleProbeStub: ScopedTestDoubleProbe, ManualStubConformer {
    let stub: ManualStub<Self>

    func track(_ value: Int) {
        stub.call(value)
    }
}

private actor ScopedAsyncInvocationGate {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            started = true
            startWaiters.forEach { $0.resume() }
            startWaiters.removeAll()
            releaseContinuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard started == false else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private func makeScopedTestDoubleStub() throws -> Stub<any ScopedTestDoubleProbe> {
    try Stub<any ScopedTestDoubleProbe>(.method(Int.self, returning: Void.self))
}

private func makeScopedQueuedTestDoubleStub() throws -> Stub<any ScopedQueuedTestDoubleProbe> {
    try Stub<any ScopedQueuedTestDoubleProbe>(.method(returning: Int.self))
}

private func makeScopedSuspendedTestDoubleStub() throws -> Stub<any ScopedSuspendedTestDoubleProbe> {
    try Stub<any ScopedSuspendedTestDoubleProbe>(
        .method(returning: Int.self, isAsync: true)
    )
}

@Suite struct SwiftTestingIntegrationTests {
    @Test(.testDoubles)
    func testDoubleScopeAllowsUsedRegistrations() throws {
        let stub = try makeScopedTestDoubleStub()
        stub.when { $0.track(42) }.thenDoNothing()

        stub().track(42)
    }

    @Test(.strictTestDoubles)
    func strictTestDoubleScopeAllowsVerifiedInteractions() throws {
        let stub = try makeScopedTestDoubleStub()
        stub.when { $0.track(42) }.thenDoNothing()

        stub().track(42)
        stub.verify { $0.track(42) }
    }

    @Test func scopeReportsUnusedRegistrations() throws {
        let session = TestDoubleSession()
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedTestDoubleStub()
            stub.when { $0.track(42) }.thenDoNothing()
        }

        #expect(
            session.diagnostics(
                checkingUnusedRegistrations: true,
                checkingUnverifiedInteractions: false
            ).contains { $0.contains("Unused stub registrations") })
    }

    @Test func scopeExposesStructuredIssuesWithoutChangingDiagnostics() throws {
        let session = TestDoubleSession()
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedTestDoubleStub().named("analytics")
            stub.when { $0.track(42) }.thenDoNothing()
        }

        let issues = session.issues(
            checkingUnusedRegistrations: true,
            checkingUnverifiedInteractions: false
        )
        let issue = try #require(issues.first)
        #expect(issue.kind == .unusedRegistrations)
        #expect(issue.testDoubleName == "analytics")
        #expect(issue.message.contains("Unused stub registrations"))
        #expect(
            session.diagnostics(
                checkingUnusedRegistrations: true,
                checkingUnverifiedInteractions: false
            ) == issues.map(\.description)
        )
    }

    @Test func strictScopeReportsUnverifiedInteractions() throws {
        let session = TestDoubleSession()
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedTestDoubleStub()
            stub.when { $0.track(42) }.thenDoNothing()
            stub().track(42)
        }

        #expect(
            session.diagnostics(
                checkingUnusedRegistrations: true,
                checkingUnverifiedInteractions: true
            ).contains { $0.contains("Expected no more interactions") })
    }

    @Test func strictnessIncludesLifecycleChecks() {
        #expect(TestDoubleStrictness.strict.contains(.noUnconsumedBehaviorQueues))
        #expect(TestDoubleStrictness.strict.contains(.noPendingSuspensions))
        #expect(TestDoubleStrictness.strict.contains(.noPendingCallbackCaptures))
        #expect(TestDoubleStrictness.strict.contains(.noEscapedTestDoubles))
        #expect(TestDoubleStrictness.strict.contains(.noUnfinishedAsyncInvocations))
        #expect(TestDoubleStrictness.strict.contains(.noUnconsumedInvocationStreams))
        #expect(TestDoubleStrictness.strict.contains(.noOpenStreamControllers))
    }

    @Test func scopeReportsOpenStreamControllers() throws {
        let session = TestDoubleSession()
        let issues = TestDoubleTestingContext.$session.withValue(session) {
            let controller = AsyncStreamController<Int>().named("updates")
            return withExtendedLifetime(controller) {
                session.issues(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingOpenStreamControllers: true
                )
            }
        }

        let issue = try #require(issues.first)
        #expect(issue.kind == .openStreamController)
        #expect(issue.testDoubleName == nil)
        #expect(issue.message.contains("stream controller 'updates' has not been finished or cancelled"))
        #expect(issue.description == issue.message)
    }

    @Test func stubbedStreamsReportTheirDoubleNameSeparatelyFromTheControllerLabel() throws {
        let session = TestDoubleSession()
        let issues = TestDoubleTestingContext.$session.withValue(session) {
            let double = ClosureDouble<Int, AsyncStream<Int>>().named("feed")
            let controller = double.when(equal: 0).thenStream().named("updates")
            defer { controller.finish() }
            return session.issues(
                checkingUnusedRegistrations: false,
                checkingUnverifiedInteractions: false,
                checkingOpenStreamControllers: true
            )
        }

        let issue = try #require(issues.first)
        #expect(issue.testDoubleName == "feed")
        #expect(issue.message.contains("stream controller 'updates'"))
        #expect(issue.description == "Test double 'feed':\n\(issue.message)")
    }

    @Test func scopeAcceptsFinishedStreamControllers() {
        let session = TestDoubleSession()
        let diagnostics = TestDoubleTestingContext.$session.withValue(session) {
            let controller = AsyncThrowingStreamController<Int>().named("updates")
            controller.finish()
            return session.diagnostics(
                checkingUnusedRegistrations: false,
                checkingUnverifiedInteractions: false,
                checkingOpenStreamControllers: true
            )
        }

        #expect(diagnostics.isEmpty)
    }

    @Test(.testDoubles(strictness: []))
    func customStrictnessCanDisableAutomaticChecks() {
        let scope = TestDoubleScope(strictness: .noMoreInteractions)
        #expect(scope.strictness == .noMoreInteractions)
    }

    @Test(.testDoubles, arguments: ["alpha", "beta"])
    func automaticNamesAreStableWithinParameterizedCases(_ caseName: String) throws {
        let session = try #require(TestDoubleTestingContext.session)
        let first = try makeScopedTestDoubleStub()
        let second = try makeScopedTestDoubleStub()
        first.when { $0.track(Match.any()) }.thenDoNothing()
        second.when { $0.track(Match.any()) }.thenDoNothing()
        first().track(caseName.count)
        second().track(caseName.count + 1)

        let diagnostics = session.diagnostics(
            checkingUnusedRegistrations: false,
            checkingUnverifiedInteractions: true
        )
        #expect(diagnostics.contains { $0.contains("case double 1") })
        #expect(diagnostics.contains { $0.contains("case double 2") })
    }

    @Test func explicitNamesOverrideAutomaticSessionNames() throws {
        let session = TestDoubleSession(
            automaticNamePrefix: "parameterized case"
        )
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedTestDoubleStub().named("payment gateway")
            stub.when { $0.track(Match.any()) }.thenDoNothing()
            stub().track(42)
        }

        let diagnostics = session.diagnostics(
            checkingUnusedRegistrations: false,
            checkingUnverifiedInteractions: true
        )
        #expect(diagnostics.contains { $0.contains("Test double 'payment gateway'") })
        #expect(diagnostics.contains { $0.contains("parameterized case") } == false)
    }

    @Test func scopeReportsUnconsumedFiniteBehaviorQueuesWithDoubleName() throws {
        let session = TestDoubleSession(automaticNamePrefix: "retry case")
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedQueuedTestDoubleStub()
            _ = stub.when { $0.nextValue() }.thenQueue(1, 2)
            func queueIssue() throws -> TestDoubleIssue {
                let issues = session.issues(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingUnconsumedBehaviorQueues: true
                )
                #expect(issues.count == 1)
                return try #require(issues.first)
            }
            #expect(try queueIssue().testDoubleName == "retry case double 1")
            stub.named("retry loader")
            let issue = try queueIssue()
            #expect(issue.kind == .unconsumedBehaviorQueue)
            #expect(issue.testDoubleName == "retry loader")
            #expect(issue.message.contains("2 answers remain"))
            #expect(issue.message.contains("retry loader") == false)
            #expect(issue.description == "Test double 'retry loader':\n\(issue.message)")
            #expect(
                session.diagnostics(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingUnconsumedBehaviorQueues: true
                ) == [issue.description]
            )
        }
    }

    @Test func scopeReportsParkedSuspensions() async throws {
        let session = TestDoubleSession()
        let diagnostics = try await TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedSuspendedTestDoubleStub().named("feed loader")
            let suspension = await stub.when { await $0.load() }.thenSuspend()
            let task = Task { await stub().load() }
            await suspension.waitForCall()

            let diagnostics = session.diagnostics(
                checkingUnusedRegistrations: false,
                checkingUnverifiedInteractions: false,
                checkingPendingSuspensions: true
            )
            suspension.resume(returning: 42)
            #expect(await task.value == 42)
            return diagnostics
        }

        #expect(
            diagnostics.contains {
                $0.hasPrefix("Test double 'feed loader':\nExpected every suspended call for ")
                    && $0.contains("1 call remains parked")
            }
        )
    }

    @Test func scopeReportsPendingCallbackCaptures() {
        let session = TestDoubleSession()
        let diagnostics = TestDoubleTestingContext.$session.withValue(session) {
            let callbacks = CallbackCapture<Int>().named("completion")
            callbacks.capture { _ in }
            return session.diagnostics(
                checkingUnusedRegistrations: false,
                checkingUnverifiedInteractions: false,
                checkingPendingCallbackCaptures: true
            )
        }

        #expect(
            diagnostics.contains {
                $0.contains("captured callbacks 'completion'")
                    && $0.contains("1 callback remains")
            }
        )
    }

    @Test func failureArtifactsIncludeTimelinesAndChangedFixtureDiffs() throws {
        let session = TestDoubleSession()
        let attachments = try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedQueuedTestDoubleStub().named("price loader")
            let recording = RecordingSession(
                comparingAgainst: InteractionFixture(),
                named: "weather fixture"
            )
            stub.when { $0.nextValue() }
                .thenRecord(as: "temperature", into: recording) { 21 }

            #expect(stub().nextValue() == 21)
            return session.failureAttachments()
        }

        let timeline = try #require(
            attachments.first { $0.name == "price-loader-timeline.txt" }
        )
        #expect(timeline.contents.contains("stubbed requirement_0()"))

        let fixtureDiff = try #require(
            attachments.first { $0.name == "weather-fixture-fixture.diff" }
        )
        #expect(fixtureDiff.contents.hasPrefix("--- expected\n+++ recorded"))
        #expect(fixtureDiff.contents.contains(#""temperature""#))
    }

    @Test func unchangedFixtureDoesNotCreateADiffAttachment() {
        let session = TestDoubleSession()
        let attachments = TestDoubleTestingContext.$session.withValue(session) {
            _ = RecordingSession(
                comparingAgainst: InteractionFixture(),
                named: "empty fixture"
            )
            return session.failureAttachments()
        }

        #expect(attachments.isEmpty)
    }

    @Test func scopeReportsEscapedGeneratedProtocolValues() throws {
        let session = TestDoubleSession()
        var escapedValue: (any ScopedQueuedTestDoubleProbe)?
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedQueuedTestDoubleStub().named("escaped loader")
            escapedValue = stub()
        }
        let diagnostics = session.diagnostics(
            checkingUnusedRegistrations: false,
            checkingUnverifiedInteractions: false,
            checkingEscapedTestDoubles: true
        )

        #expect(
            diagnostics.contains {
                $0.hasPrefix("Test double 'escaped loader':\nTest double outlived its test scope")
            }
        )
        withExtendedLifetime(escapedValue) {}
    }

    @Test func scopeReportsEscapedManualControllersAndInjectedClosures() {
        let session = TestDoubleSession()
        var escapedFunction: ((Int) -> Void)?
        TestDoubleTestingContext.$session.withValue(session) {
            let stub = ManualStub<ScopedTestDoubleProbeStub>().named("event sink")
            let value = stub()
            escapedFunction = { value.track($0) }
        }
        let diagnostics = session.diagnostics(
            checkingUnusedRegistrations: false,
            checkingUnverifiedInteractions: false,
            checkingEscapedTestDoubles: true
        )

        #expect(
            diagnostics.contains {
                $0.hasPrefix("Test double 'event sink':\nTest double outlived its test scope")
            }
        )
        withExtendedLifetime(escapedFunction) {}
    }

    @Test func scopeAcceptsDoublesReleasedBeforeTeardown() throws {
        let session = TestDoubleSession()
        try TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedQueuedTestDoubleStub()
            withExtendedLifetime(stub()) {}
        }

        #expect(
            session.diagnostics(
                checkingUnusedRegistrations: false,
                checkingUnverifiedInteractions: false,
                checkingEscapedTestDoubles: true
            ).isEmpty
        )
    }

    @Test func scopeReportsAsyncInvocationsStillRunningAtTeardown() async throws {
        let session = TestDoubleSession()
        let gate = ScopedAsyncInvocationGate()
        try await TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedSuspendedTestDoubleStub().named("background loader")
            await stub.when { await $0.load() }.then { () async -> Int in
                await gate.suspend()
                return 42
            }
            let task = Task { await stub().load() }
            await gate.waitUntilStarted()

            let diagnostics = session.diagnostics(
                checkingUnusedRegistrations: false,
                checkingUnverifiedInteractions: false,
                checkingUnfinishedAsyncInvocations: true
            )
            #expect(
                diagnostics.contains {
                    $0.contains("Test double 'background loader'")
                        && $0.contains("1 invocation still running")
                        && $0.contains("requirement_0")
                }
            )

            await gate.release()
            #expect(await task.value == 42)
            #expect(
                session.diagnostics(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingUnfinishedAsyncInvocations: true
                ).isEmpty
            )
        }
    }

    @Test func scopeReportsUnreadInvocationStreamCalls() async throws {
        let session = TestDoubleSession()
        try await TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedTestDoubleStub().named("analytics")
            let calls = stub.when { $0.track(Match.any()) }
            calls.thenDoNothing()
            let stream: InvocationStream<Int> = calls.stream()

            stub().track(42)
            #expect(
                session.diagnostics(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingUnconsumedInvocationStreams: true
                ).contains {
                    $0.hasPrefix("Test double 'analytics':\nExpected the invocation stream for ")
                        && $0.contains("1 unread invocation remains")
                }
            )

            var iterator = stream.makeAsyncIterator()
            #expect(await iterator.next() == 42)
            #expect(
                session.diagnostics(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingUnconsumedInvocationStreams: true
                ).isEmpty
            )
        }
    }

    @Test func scopeAcceptsAnIntentionallyCancelledInvocationStream() async throws {
        let session = TestDoubleSession()
        try await TestDoubleTestingContext.$session.withValue(session) {
            let stub = try makeScopedTestDoubleStub()
            let calls = stub.when { $0.track(Match.any()) }
            calls.thenDoNothing()
            let stream: InvocationStream<Int> = calls.stream()
            let clock = ManualStubClock()
            let next = Task {
                var iterator = stream.makeAsyncIterator()
                return await iterator.next(within: .seconds(1), using: clock)
            }
            await clock.waitForSleepers(atLeast: 1)
            next.cancel()

            #expect(await next.value == nil)
            #expect(
                session.diagnostics(
                    checkingUnusedRegistrations: false,
                    checkingUnverifiedInteractions: false,
                    checkingUnconsumedInvocationStreams: true
                ).isEmpty
            )
        }
    }
}
