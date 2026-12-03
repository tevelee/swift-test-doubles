import IssueReporting

private struct StubEntryRegistrationResult {
    let signature: String
    let scenarioName: String?
    let shadowedBy: StubBehaviorRegistry.ShadowingRegistration?
}

extension StubRecorder {
    func addAsyncStub(
        method: Int,
        matchers: [ParameterMatcher],
        matchesEmptyArgumentsExactly: Bool = false,
        location: StubSourceLocation? = nil,
        sideEffects: StubBehaviorRegistry.SideEffects = .init(),
        handler: @escaping ([Any]) async throws -> Any
    ) {
        guard runtimeMethod(for: method)?.isAsync == true else {
            preconditionFailure(
                "[TestDoubles] Suspending handlers require an async Stub requirement. "
                    + "Synchronous requirements support only immediate handlers."
            )
        }
        addEntry(
            method: method,
            matchers: matchers,
            matchesEmptyArgumentsExactly: matchesEmptyArgumentsExactly,
            behavior: .suspending(handler),
            location: location,
            sideEffects: sideEffects
        )
    }

    func addReturnValue(
        method: Int,
        matchers: [ParameterMatcher],
        matchesEmptyArgumentsExactly: Bool = false,
        location: StubSourceLocation? = nil,
        sideEffects: StubBehaviorRegistry.SideEffects = .init(),
        value: Any
    ) {
        addEntry(
            method: method,
            matchers: matchers,
            matchesEmptyArgumentsExactly: matchesEmptyArgumentsExactly,
            behavior: .fixed(.success(value)),
            location: location,
            sideEffects: sideEffects
        )
    }

    func addFixedResultSequence(
        method: Int,
        matchers: [ParameterMatcher],
        matchesEmptyArgumentsExactly: Bool = false,
        location: StubSourceLocation? = nil,
        sideEffects: StubBehaviorRegistry.SideEffects = .init(),
        answers: [(QueuedAnswer, RepeatCount)]
    ) -> ConsumableResults {
        let sequence = ConsumableResults(answers)
        addEntry(
            method: method,
            matchers: matchers,
            matchesEmptyArgumentsExactly: matchesEmptyArgumentsExactly,
            behavior: .fixedSequence(sequence),
            location: location,
            sideEffects: sideEffects
        )
        return sequence
    }

    func addStub(
        method: Int,
        matchers: [ParameterMatcher],
        matchesEmptyArgumentsExactly: Bool = false,
        location: StubSourceLocation? = nil,
        sideEffects: StubBehaviorRegistry.SideEffects = .init(),
        returnValue: @escaping @Sendable ([Any]) throws -> Any
    ) {
        addEntry(
            method: method,
            matchers: matchers,
            matchesEmptyArgumentsExactly: matchesEmptyArgumentsExactly,
            behavior: .immediate(returnValue),
            location: location,
            sideEffects: sideEffects
        )
    }

    func clearConfiguredBehaviors() {
        removeFromLockedPolicy { $0.behaviorRegistry.removeAll() }
    }

    private func addEntry(
        method: Int,
        matchers: [ParameterMatcher],
        matchesEmptyArgumentsExactly: Bool,
        behavior: StubEntry.Behavior,
        location: StubSourceLocation?,
        sideEffects: StubBehaviorRegistry.SideEffects
    ) {
        let scenarioName = TestDoubleScenarioContext.name
        let registration = registerEntry(
            method: method,
            matchers: matchers,
            matchesEmptyArgumentsExactly: matchesEmptyArgumentsExactly,
            behavior: behavior,
            location: location,
            scenarioName: scenarioName,
            sideEffects: sideEffects
        )

        // Predicates and issue reporting are user-visible work, kept off the
        // recorder lock.
        if let location {
            reportShadowing(registration, at: location)
        }
    }

    private func registerEntry(
        method: Int,
        matchers: [ParameterMatcher],
        matchesEmptyArgumentsExactly: Bool,
        behavior: StubEntry.Behavior,
        location: StubSourceLocation?,
        scenarioName: String?,
        sideEffects: StubBehaviorRegistry.SideEffects
    ) -> StubEntryRegistrationResult {
        let catalog = withLockedPolicy { $0.methodCatalog }
        let signature = catalog.diagnosticSignature(method: method, matchers: matchers)
        let entry = StubEntry(
            matchers: matchers,
            matchesEmptyArgumentsExactly: matchesEmptyArgumentsExactly,
            diagnosticSignature: signature,
            scenarioName: scenarioName,
            sourceLocation: location,
            behavior: behavior,
            sideEffects: sideEffects
        )
        while true {
            let snapshot = withLockedPolicy { $0.behaviorRegistry.snapshot(for: method) }
            let prepared = snapshot.preparingToAdd(entry)
            // Keep replaced index storage alive until after unlocking, too.
            let committed = withExtendedLifetime(snapshot) {
                withLockedPolicy { policy in
                    guard policy.behaviorRegistry.isCurrent(snapshot) else { return false }
                    policy.behaviorRegistry.add(prepared, for: method)
                    return true
                }
            }
            guard committed else { continue }
            return StubEntryRegistrationResult(
                signature: signature,
                scenarioName: scenarioName,
                shadowedBy: prepared.shadowedBy
            )
        }
    }

    private func reportShadowing(
        _ registration: StubEntryRegistrationResult,
        at location: StubSourceLocation
    ) {
        guard let shadowedBy = registration.shadowedBy else { return }
        let newScenario =
            registration.scenarioName.map {
                " while applying scenario '\($0)'"
            } ?? ""
        let previousScenario =
            shadowedBy.scenarioName.map {
                " (from scenario '\($0)')"
            } ?? ""
        let message =
            "[TestDoubles] Unreachable stub registration\(newScenario): \(registration.signature) can never "
            + "match because the earlier registration \(shadowedBy.signature)\(previousScenario) accepts "
            + "every call it would. Under first-match-wins, register specific "
            + "matchers before broad fallbacks."
        reportIssue(
            message,
            fileID: location.fileID,
            filePath: location.filePath,
            line: location.line,
            column: location.column
        )
    }
}
