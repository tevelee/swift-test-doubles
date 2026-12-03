import InternalRuntimeContract

/// A reusable description of one method, property, subscript, static member,
/// or initializer call.
///
/// Create a pattern with `when`, then use the same value to configure its
/// behavior, verify its call count, read prior arguments, or observe future
/// calls. Matchers remain attached to the pattern, so the invocation only
/// needs to be described once.
public struct CallPattern<Result>: Sendable {
    let recorder: StubRecorder
    let recording: RecordedCall
    let origin: InvocationOrigin?
    let sideEffects: StubBehaviorRegistry.SideEffects

    init(
        recorder: StubRecorder,
        recording: RecordedCall,
        origin: InvocationOrigin? = nil,
        sideEffects: StubBehaviorRegistry.SideEffects = .init()
    ) {
        self.recorder = recorder
        self.recording = recording
        self.origin = origin
        self.sideEffects = sideEffects
    }

    // MARK: - thenReturn

    // `times:` selects one of two shapes for a fixed-return behavior, and
    // which one you get without writing `times:` at all depends on whether
    // you keep chaining:
    //
    //   .thenReturn(x)               // bare — see below
    //   .thenReturn(x, times: 3)     // explicit bounded
    //   .thenReturn(x, times: 1...)  // explicit unbounded
    //
    // The bounded shape returns a `StubBehaviorChain` so more behaviors can
    // be appended; the unbounded shape returns `ConfiguredCall`, since
    // another behavior cannot sensibly follow "every call from here on," but
    // the configured call should remain available for verification and
    // inspection. The bounded overload is marked `@_disfavoredOverload`.
    // That makes a bare call position-sensitive: left terminal it resolves to
    // the unbounded interaction handle, while a following `.then...` forces
    // the bounded chain overload and makes the answer one-shot.
    //
    // A bounded run that reaches the end of the chain with nothing after it
    // is not the same as unbounded: it fails with a diagnostic once its
    // count is exceeded, rather than repeating. If you want a value to
    // repeat forever, say so with an unbounded `times:` (or the bare form,
    // which defaults there when nothing follows) — a bounded count means
    // exactly that many, and no more.

    /// Returns `value` for `times` consecutive matching invocations.
    ///
    /// `times` counts this behavior's own matching calls. A later behavior in
    /// the chain takes over after exactly that many calls. `after:` delays
    /// delivery and requires an async requirement.
    @discardableResult
    @_disfavoredOverload
    public func thenReturn(
        _ value: Result,
        after delay: Duration? = nil,
        times: Int = 1
    ) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        recorder.requireReturnValueMatchesRuntimeType(
            value,
            for: recording.methodIndex
        )
        let count = validatedRepeatCount(times)
        return makeBehaviorChain([(fixedAnswer(.success(value), after: delay), .exactly(count))])
    }

    /// Returns `value` to every matching invocation from here on. This is
    /// terminal: the returned handle supports interaction operations but no
    /// further behavior can be chained after it.
    ///
    /// Omitting `times:` entirely also resolves here whenever nothing
    /// follows, so a plain `stub.when { ... }.thenReturn(x)` with no further
    /// configuration means "always return x" — the common case for a
    /// single-behavior stub.
    @discardableResult
    public func thenReturn(
        _ value: Result,
        after delay: Duration? = nil,
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        recorder.requireReturnValueMatchesRuntimeType(
            value,
            for: recording.methodIndex
        )
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(fixedAnswer(.success(value), after: delay), .unbounded)])
        return configuredCall
    }

    /// Returns the listed values to consecutive matching invocations in
    /// order, then keeps returning the final value forever. This is
    /// terminal: nothing can be chained after it, since its last entry is
    /// always unbounded.
    ///
    /// Each value here is implicitly one-shot except the last, which is
    /// unbounded — the same as chaining bare `thenReturn(_:)` calls for
    /// each. There's no `times:` form of this overload: to repeat one of
    /// these values a specific number of times, use `times:` on that
    /// value's own `thenReturn` call instead of listing it out repeatedly or
    /// trying to apply a count across the whole list. Each registration
    /// consumes its own sequence, so a more specific registration does not
    /// advance a general fallback.
    @discardableResult
    public func thenReturn(
        _ first: Result,
        _ second: Result,
        _ rest: Result...
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        let values = [first, second] + rest
        for value in values {
            recorder.requireReturnValueMatchesRuntimeType(
                value,
                for: recording.methodIndex
            )
        }
        _ = makeBehaviorChain(
            values.dropLast().map { (.value(.success($0)), .exactly(1)) }
                + [(.value(.success(rest.last ?? second)), .unbounded)]
        )
        return configuredCall
    }

    // MARK: - thenThrow

    /// Throws `error` for `times` consecutive matching invocations.
    ///
    /// The recorded requirement must be throwing. For a concrete
    /// typed-throws requirement, `error` must be compatible with its declared
    /// error type.
    ///
    /// A later behavior in the chain takes over after exactly that many
    /// matching calls.
    @discardableResult
    @_disfavoredOverload
    public func thenThrow<Failure: Error>(
        _ error: Failure,
        after delay: Duration? = nil,
        times: Int = 1
    ) -> StubBehaviorChain<Result> {
        let method = requireOrdinaryResult()
        requireValidThrownError(error, for: method)
        let count = validatedRepeatCount(times)
        return makeBehaviorChain([(fixedAnswer(.failure(error), after: delay), .exactly(count))])
    }

    /// Throws `error` to every matching invocation from here on. This is
    /// terminal: nothing can be chained after it.
    ///
    /// Omitting `times:` entirely also resolves here whenever nothing
    /// follows, so a plain `stub.when { ... }.thenThrow(x)` with no further
    /// configuration means "always throw x."
    @discardableResult
    public func thenThrow<Failure: Error>(
        _ error: Failure,
        after delay: Duration? = nil,
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        let method = requireOrdinaryResult()
        requireValidThrownError(error, for: method)
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(fixedAnswer(.failure(error), after: delay), .unbounded)])
        return configuredCall
    }

    /// Halts the process with an actionable diagnostic for every matching
    /// invocation from here on, instead of returning or throwing. This is
    /// terminal, like the unbounded `thenReturn`/`thenThrow`: nothing can be
    /// chained after it.
    ///
    /// Use this to turn an overrun — a call count you didn't account for —
    /// into a hard failure instead of letting the preceding behavior repeat.
    /// The diagnostic reports the method, its arguments, and every registered
    /// stub, the same as an unstubbed call; `message` is an optional
    /// addendum explaining why this call is unexpected.
    @discardableResult
    public func thenFatalError(_ message: String? = nil) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        _ = makeBehaviorChain([(.fatal(message: message), .unbounded)])
        return configuredCall
    }

    /// Parks every matching invocation from here on, never completing it, to
    /// model a dependency that has wedged. This is terminal, like the
    /// unbounded `thenReturn`/`thenThrow`: nothing can be chained after it.
    ///
    /// The requirement must be async. A parked call stays suspended even if
    /// its task is cancelled — reacting to cancellation is
    /// `thenAwaitCancellation`'s contract — so drive it from a task the test
    /// does not await, and pair it with the timeout path under test. The
    /// invocation is recorded before parking, so verification (including
    /// `verify(_:within:)`) observes calls that never complete.
    @discardableResult
    public func thenNeverReturn() -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        _ = makeBehaviorChain([(neverAnswer(), .unbounded)])
        return configuredCall
    }

    /// Forwards `times` matching invocations to the spy's real target.
    ///
    /// A later behavior takes over after exactly that many matching calls.
    /// Omitting `times:` resolves here when another behavior follows, making
    /// this intermediate behavior exactly once.
    ///
    /// Only a `Spy` can forward. Forwarded calls are recorded and verifiable
    /// like any other.
    @discardableResult
    @_disfavoredOverload
    public func thenForward(times: Int = 1) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        return makeBehaviorChain([
            (forwardAnswer(), .exactly(validatedRepeatCount(times)))
        ])
    }

    /// Forwards every matching invocation from here on to the spy's real
    /// target, as if no registration had matched. This is terminal, like the
    /// unbounded `thenReturn`/`thenThrow`: nothing can be chained after it.
    ///
    /// Only a `Spy` can forward. Under first-match-wins, a standalone
    /// `thenForward()` registered before a broader override punches a hole
    /// through it, keeping the real behavior for the arguments it matches.
    /// At the end of a chain it hands the remaining calls back to the live
    /// implementation, such as failing twice and then recovering for real.
    /// Forwarded calls are recorded and verifiable like any other.
    @discardableResult
    public func thenForward(
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(forwardAnswer(), .unbounded)])
        return configuredCall
    }

    /// Parks every matching invocation from here on and hands control to the
    /// returned suspension: the test awaits the call's arrival with
    /// `waitForCall(count:)`, asserts whatever must hold while the call is in
    /// flight, then completes it with `resume(returning:)` or
    /// `resume(throwing:)`. Parked calls resume in arrival order. This is
    /// terminal, like the unbounded `thenReturn`/`thenThrow`: nothing can be
    /// chained after it.
    ///
    /// The requirement must be async. A parked call stays suspended even if
    /// its task is cancelled; the suspension is the only thing that completes
    /// it. Resuming with no call parked is a test bug and halts with a
    /// diagnostic. The invocation is recorded before parking, so verification
    /// observes calls still in flight.
    public func thenSuspend() -> StubSuspension<Result> {
        let method = requireOrdinaryResult()
        requireAsyncRequirement(configuring: "thenSuspend")
        let suspension = StubSuspension<Result>(
            recorder: recorder,
            recording: recording,
            method: method
        )
        TestDoubleTestingContext.session?.register(
            TestDoubleTeardownCheck(kind: .pendingSuspension, owner: recorder) { [weak suspension] in
                suspension?.teardownDiagnostic()
            }
        )
        addAsyncStubBehavior { _, _ in
            try await suspension.park()
        }
        return suspension
    }

    /// Parks every matching invocation from here on until its task is
    /// cancelled, then completes it the way a well-behaved dependency would:
    /// a throwing requirement throws `CancellationError`, and a non-throwing
    /// `Void` requirement returns. A non-throwing requirement with a result
    /// has no implicit outcome; use `thenAwaitCancellation(returning:)`. This
    /// is terminal, like the unbounded `thenReturn`/`thenThrow`.
    ///
    /// The requirement must be async. A call whose task is already cancelled
    /// completes immediately, and the invocation is recorded before parking,
    /// so verification observes calls still awaiting cancellation.
    @discardableResult
    public func thenAwaitCancellation() -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        requireImplicitCancellationOutcome(returning: Result.self)
        _ = makeBehaviorChain([(awaitCancellationAnswer(nil), .unbounded)])
        return configuredCall
    }

    /// Parks every matching invocation from here on until its task is
    /// cancelled, then completes it with `value`. This is terminal, like the
    /// unbounded `thenReturn`/`thenThrow`. See
    /// ``CallPattern/thenAwaitCancellation()`` for the full contract.
    @discardableResult
    public func thenAwaitCancellation(returning value: Result) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        recorder.requireReturnValueMatchesRuntimeType(
            value,
            for: recording.methodIndex
        )
        _ = makeBehaviorChain([(awaitCancellationAnswer(.success(value)), .unbounded)])
        return configuredCall
    }

    /// Parks every matching invocation from here on until its task is
    /// cancelled, then throws `error`. This is terminal, like the unbounded
    /// `thenReturn`/`thenThrow`. See ``CallPattern/thenAwaitCancellation()``
    /// for the full contract.
    @discardableResult
    public func thenAwaitCancellation<Failure: Error>(
        throwing error: Failure
    ) -> ConfiguredCall<Result> {
        let method = requireOrdinaryResult()
        requireValidThrownError(error, for: method)
        _ = makeBehaviorChain([(awaitCancellationAnswer(.failure(error)), .unbounded)])
        return configuredCall
    }

    /// Handles `times` matching invocations while preserving an escaping
    /// first argument's concrete closure type.
    ///
    /// Omitting `times:` resolves here when another behavior follows, making
    /// this intermediate handler exactly once.
    @discardableResult
    @_disfavoredOverload
    public func thenEscaping<FirstArgument, each AdditionalArgument>(
        times: Int = 1,
        _ handler:
            @escaping @Sendable (
                FirstArgument,
                repeat each AdditionalArgument
            ) throws -> Result
    ) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        return makeBehaviorChain([
            (escapingImmediateAnswer(handler), .exactly(validatedRepeatCount(times)))
        ])
    }

    /// Handles every matching invocation from here on while preserving an
    /// escaping first argument's concrete closure type.
    @discardableResult
    public func thenEscaping<FirstArgument, each AdditionalArgument>(
        times: PartialRangeFrom<Int> = 1...,
        _ handler:
            @escaping @Sendable (
                FirstArgument,
                repeat each AdditionalArgument
            ) throws -> Result
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(escapingImmediateAnswer(handler), .unbounded)])
        return configuredCall
    }

    /// Asynchronously handles `times` matching invocations while preserving
    /// an escaping first argument's concrete closure type.
    @discardableResult
    @_disfavoredOverload
    public func thenEscaping<FirstArgument, each AdditionalArgument>(
        times: Int = 1,
        _ handler:
            @escaping (
                FirstArgument,
                repeat each AdditionalArgument
            ) async throws -> Result
    ) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        return makeBehaviorChain([
            (escapingSuspendingAnswer(handler), .exactly(validatedRepeatCount(times)))
        ])
    }

    /// Asynchronously handles every matching invocation from here on while
    /// preserving an escaping first argument's concrete closure type.
    @discardableResult
    public func thenEscaping<FirstArgument, each AdditionalArgument>(
        times: PartialRangeFrom<Int> = 1...,
        _ handler:
            @escaping (
                FirstArgument,
                repeat each AdditionalArgument
            ) async throws -> Result
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(escapingSuspendingAnswer(handler), .unbounded)])
        return configuredCall
    }

    /// Handles `times` matching invocations whose sole argument needs to
    /// preserve its concrete value type.
    ///
    /// A handler that throws at runtime requires a throwing requirement.
    @discardableResult
    @_disfavoredOverload
    public func then<Argument>(
        times: Int = 1,
        _ handler: @escaping @Sendable (Argument) throws -> Result
    ) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        return makeBehaviorChain([
            (unaryImmediateAnswer(handler), .exactly(validatedRepeatCount(times)))
        ])
    }

    /// Handles every matching invocation from here on whose sole argument
    /// needs to preserve its concrete value type.
    @discardableResult
    public func then<Argument>(
        times: PartialRangeFrom<Int> = 1...,
        _ handler: @escaping @Sendable (Argument) throws -> Result
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(unaryImmediateAnswer(handler), .unbounded)])
        return configuredCall
    }

    /// Handles `times` matching invocations with typed arguments.
    ///
    /// Handler arguments match a leading prefix of the requirement's
    /// arguments. Omitting `times:` resolves here when another behavior
    /// follows, making this intermediate handler exactly once.
    ///
    /// - Precondition: Handler arguments match a leading prefix of the
    ///   requirement's arguments in type and order. Trailing arguments may be
    ///   omitted. A handler that throws at runtime requires a throwing
    ///   requirement.
    @discardableResult
    @_disfavoredOverload
    public func then<each Argument>(
        times: Int = 1,
        _ handler: @escaping @Sendable (repeat each Argument) throws -> Result
    ) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        return makeBehaviorChain([
            (packedImmediateAnswer(handler), .exactly(validatedRepeatCount(times)))
        ])
    }

    /// Handles every matching invocation from here on with typed arguments.
    @discardableResult
    public func then<each Argument>(
        times: PartialRangeFrom<Int> = 1...,
        _ handler: @escaping @Sendable (repeat each Argument) throws -> Result
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(packedImmediateAnswer(handler), .unbounded)])
        return configuredCall
    }

    /// Asynchronously handles `times` matching invocations with typed
    /// arguments.
    ///
    /// The closure intentionally carries its creation actor or executor, so an
    /// async stub configured from an actor resumes there.
    ///
    /// - Precondition: Handler arguments match a leading prefix of the
    ///   requirement's arguments in type and order. The requirement must be
    ///   async, and a handler that throws at runtime requires a throwing
    ///   requirement.
    @discardableResult
    @_disfavoredOverload
    public func then<each Argument>(
        times: Int = 1,
        _ handler: @escaping (repeat each Argument) async throws -> Result
    ) -> StubBehaviorChain<Result> {
        requireOrdinaryResult()
        return makeBehaviorChain([
            (packedSuspendingAnswer(handler), .exactly(validatedRepeatCount(times)))
        ])
    }

    /// Asynchronously handles every matching invocation from here on with
    /// typed arguments.
    @discardableResult
    public func then<each Argument>(
        times: PartialRangeFrom<Int> = 1...,
        _ handler: @escaping (repeat each Argument) async throws -> Result
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        validateUnboundedRepeatCount(times)
        _ = makeBehaviorChain([(packedSuspendingAnswer(handler), .unbounded)])
        return configuredCall
    }

    @discardableResult
    func requireOrdinaryResult() -> RuntimeMethod {
        let method = requireRuntimeMethod()
        guard method.kind != .initializer,
            method.returnConvention != .selfType
        else {
            preconditionFailure(
                "[TestDoubles] Configure initializers with when and dynamic Self results with when(returningSelf:)."
            )
        }
        return method
    }

    func makeBehaviorChain(
        _ answers: [(StubRecorder.QueuedAnswer, StubRecorder.RepeatCount)]
    ) -> StubBehaviorChain<Result> {
        let sequence = recorder.addFixedResultSequence(
            method: recording.methodIndex,
            matchers: recording.resolvedMatchers,
            matchesEmptyArgumentsExactly: recording.matchesEmptyArgumentsExactly,
            location: recording.registrationLocation,
            sideEffects: sideEffects,
            answers: answers
        )
        return StubBehaviorChain(
            recorder: recorder,
            recording: recording,
            sequence: sequence,
            behaviorQueue: StubBehaviorQueue(
                sequence: sequence,
                recorder: recorder,
                recording: recording,
                requirementName: recording.name
            )
        )
    }

    /// Configures a finite, inspectable queue of fixed return values.
    ///
    /// Unlike the multi-value `thenReturn` overload, this queue has no
    /// repeating final value: an extra matching call fails, and
    /// ``StubBehaviorQueue`` can assert that every queued answer was used.
    public func thenQueue(_ first: Result, _ rest: Result...) -> StubBehaviorQueue {
        let values = [first] + rest
        for value in values {
            recorder.requireReturnValueMatchesRuntimeType(value, for: recording.methodIndex)
        }
        return makeBehaviorChain(
            values.map { (fixedAnswer(.success($0), after: nil), .exactly(1)) }
        ).behaviorQueue
    }

    /// Returns `value` after `delay` measured by `clock` for every matching
    /// invocation. Use ``TestDoubleClock`` to advance time deterministically.
    @discardableResult
    public func thenReturn(
        _ value: Result,
        after delay: Duration,
        using clock: any StubClock
    ) -> ConfiguredCall<Result> {
        requireOrdinaryResult()
        recorder.requireReturnValueMatchesRuntimeType(value, for: recording.methodIndex)
        _ = makeBehaviorChain([
            (fixedAnswer(.success(value), after: delay, using: clock), .unbounded)
        ])
        return configuredCall
    }

    /// Throws `error` after `delay` measured by `clock` for every matching
    /// invocation.
    @discardableResult
    public func thenThrow<Failure: Error>(
        _ error: Failure,
        after delay: Duration,
        using clock: any StubClock
    ) -> ConfiguredCall<Result> {
        let method = requireOrdinaryResult()
        requireValidThrownError(error, for: method)
        _ = makeBehaviorChain([
            (fixedAnswer(.failure(error), after: delay, using: clock), .unbounded)
        ])
        return configuredCall
    }

    /// Configures a finite, inspectable queue of errors.
    public func thenThrowQueue<Failure: Error>(
        _ first: Failure,
        _ rest: Failure...
    ) -> StubBehaviorQueue {
        let method = requireOrdinaryResult()
        let errors = [first] + rest
        for error in errors {
            requireValidThrownError(error, for: method)
        }
        return makeBehaviorChain(
            errors.map { (fixedAnswer(.failure($0), after: nil), .exactly(1)) }
        ).behaviorQueue
    }
}

extension CallPattern where Result == Void {
    /// Completes `times` consecutive matching invocations without performing
    /// additional work.
    @discardableResult
    @_disfavoredOverload
    public func thenDoNothing(
        after delay: Duration? = nil,
        times: Int = 1
    ) -> StubBehaviorChain<Void> {
        thenReturn((), after: delay, times: times)
    }

    /// Completes every matching invocation without performing additional
    /// work.
    ///
    /// The returned handle supports interaction operations but no further
    /// behavior can be chained after it. Omitting `times:` resolves here when
    /// this is the trailing behavior; an intermediate bare `thenDoNothing()`
    /// instead completes exactly one invocation.
    @discardableResult
    public func thenDoNothing(
        after delay: Duration? = nil,
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        thenReturn((), after: delay, times: times)
    }
}

/// `times:` counts a behavior's own matching calls, not a position in the
/// chain.
func validatedRepeatCount(_ times: Int) -> Int {
    guard times >= 1 else {
        fatalError(
            "[TestDoubles] times: must be at least 1; it counts this behavior's own "
                + "matching calls, not a position in the chain."
        )
    }
    return times
}

func validateUnboundedRepeatCount(_ times: PartialRangeFrom<Int>) {
    guard times.lowerBound == 1 else {
        fatalError(
            "[TestDoubles] times: must start at 1; it counts this behavior's own "
                + "matching calls, not a position in the chain."
        )
    }
}

/// Extends a stub registration with behaviors for consecutive invocations.
///
/// Matching invocations consume behaviors in registration order. A bare
/// intermediate behavior runs exactly once, while a bare trailing behavior
/// repeats without bound. An explicitly bounded run left terminal (nothing
/// appended after it) fails with a diagnostic once its own count is exceeded.
/// See `CallPattern.thenReturn(_:times:)` for how `times:` selects between
/// the bounded and unbounded forms.
public struct StubBehaviorChain<Result> {
    let recorder: StubRecorder
    let recording: RecordedCall
    let sequence: StubRecorder.ConsumableResults
    /// An inspectable view of this registration's queued behaviors.
    public let behaviorQueue: StubBehaviorQueue

    /// An observation-only view of invocations matching this chain's call.
    public var interactions: CallInteractions {
        CallInteractions(recorder: recorder, recording: recording)
    }

    var configuredCall: ConfiguredCall<Result> {
        ConfiguredCall(recorder: recorder, recording: recording)
    }

    /// Appends a fixed return value for `times` consecutive matching
    /// invocations.
    ///
    /// A later behavior takes over after exactly that many matching calls.
    /// `after:` delays delivery and requires an async requirement. Omitting
    /// `times:` resolves here when another behavior follows, making this
    /// intermediate behavior exactly once.
    @discardableResult
    @_disfavoredOverload
    public func thenReturn(
        _ value: Result,
        after delay: Duration? = nil,
        times: Int = 1
    ) -> Self {
        recorder.requireReturnValueMatchesRuntimeType(
            value,
            for: recording.methodIndex
        )
        let count = validatedRepeatCount(times)
        sequence.append(fixedAnswer(.success(value), after: delay), times: .exactly(count))
        return self
    }

    /// Appends a fixed return value for every matching invocation from here
    /// on. This is terminal — nothing can be chained after it — and anything
    /// already appended earlier in the chain is unaffected. Omitting `times:`
    /// resolves here when this is the trailing behavior.
    @discardableResult
    public func thenReturn(
        _ value: Result,
        after delay: Duration? = nil,
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        recorder.requireReturnValueMatchesRuntimeType(
            value,
            for: recording.methodIndex
        )
        validateUnboundedRepeatCount(times)
        sequence.append(fixedAnswer(.success(value), after: delay), times: .unbounded)
        return configuredCall
    }

    /// Appends fixed return values to the behavior chain, in order, then
    /// keeps returning the final value forever. This is terminal: nothing
    /// can be chained after it, since its last entry is always unbounded.
    ///
    /// Each value here is implicitly one-shot except the last, which is
    /// unbounded — the same as appending bare `thenReturn(_:)` calls for
    /// each. There's no `times:` form of this overload — to repeat one of
    /// these values a specific number of times, use `times:` on that value's
    /// own `thenReturn` call instead.
    @discardableResult
    public func thenReturn(
        _ first: Result,
        _ second: Result,
        _ rest: Result...
    ) -> ConfiguredCall<Result> {
        let values = [first, second] + rest
        for value in values {
            recorder.requireReturnValueMatchesRuntimeType(
                value,
                for: recording.methodIndex
            )
        }
        sequence.append(contentsOf: values.dropLast().map { .value(.success($0)) })
        sequence.append(.value(.success(rest.last ?? second)), times: .unbounded)
        return configuredCall
    }

    /// Appends a fixed error for `times` consecutive matching invocations.
    ///
    /// The recorded requirement must be throwing. For a concrete typed-throws
    /// requirement, `error` must be compatible with its declared error type.
    /// Omitting `times:` resolves here when another behavior follows, making
    /// this intermediate behavior exactly once.
    @discardableResult
    @_disfavoredOverload
    public func thenThrow<Failure: Error>(
        _ error: Failure,
        after delay: Duration? = nil,
        times: Int = 1
    ) -> Self {
        let method = requireRuntimeMethod()
        requireValidThrownError(error, for: method)
        let count = validatedRepeatCount(times)
        sequence.append(fixedAnswer(.failure(error), after: delay), times: .exactly(count))
        return self
    }

    /// Appends a fixed error for every matching invocation from here on.
    /// This is terminal — nothing can be chained after it — and anything
    /// already appended earlier in the chain is unaffected. Omitting `times:`
    /// resolves here when this is the trailing behavior.
    @discardableResult
    public func thenThrow<Failure: Error>(
        _ error: Failure,
        after delay: Duration? = nil,
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        let method = requireRuntimeMethod()
        requireValidThrownError(error, for: method)
        validateUnboundedRepeatCount(times)
        sequence.append(fixedAnswer(.failure(error), after: delay), times: .unbounded)
        return configuredCall
    }

    /// Halts the process with an actionable diagnostic for every matching
    /// invocation from here on, instead of returning or throwing. This is
    /// terminal, like the unbounded `thenReturn`/`thenThrow`. See
    /// ``CallPattern/thenFatalError(_:)``.
    @discardableResult
    public func thenFatalError(_ message: String? = nil) -> ConfiguredCall<Result> {
        sequence.append(.fatal(message: message), times: .unbounded)
        return configuredCall
    }

    /// Parks every matching invocation from here on, never completing it.
    /// This is terminal, like the unbounded `thenReturn`/`thenThrow`. See
    /// ``CallPattern/thenNeverReturn()`` for the full contract.
    @discardableResult
    public func thenNeverReturn() -> ConfiguredCall<Result> {
        sequence.append(neverAnswer(), times: .unbounded)
        return configuredCall
    }

    /// Forwards `times` matching invocations to the spy's real target.
    ///
    /// A later behavior takes over after exactly that many matching calls.
    /// Omitting `times:` resolves here when another behavior follows, making
    /// this intermediate behavior exactly once.
    @discardableResult
    @_disfavoredOverload
    public func thenForward(times: Int = 1) -> Self {
        sequence.append(
            forwardAnswer(),
            times: .exactly(validatedRepeatCount(times))
        )
        return self
    }

    /// Forwards every matching invocation from here on to the spy's real
    /// target. This is terminal, like the unbounded `thenReturn`/`thenThrow`.
    /// See `CallPattern.thenForward(times:)` for the full contract.
    @discardableResult
    public func thenForward(
        times: PartialRangeFrom<Int> = 1...
    ) -> ConfiguredCall<Result> {
        validateUnboundedRepeatCount(times)
        sequence.append(forwardAnswer(), times: .unbounded)
        return configuredCall
    }

    /// Parks every matching invocation from here on until its task is
    /// cancelled, then completes it with the requirement's implicit outcome.
    /// This is terminal, like the unbounded `thenReturn`/`thenThrow`. See
    /// ``CallPattern/thenAwaitCancellation()`` for the full contract.
    @discardableResult
    public func thenAwaitCancellation() -> ConfiguredCall<Result> {
        requireImplicitCancellationOutcome(returning: Result.self)
        sequence.append(awaitCancellationAnswer(nil), times: .unbounded)
        return configuredCall
    }

    /// Parks every matching invocation from here on until its task is
    /// cancelled, then completes it with `value`. This is terminal, like the
    /// unbounded `thenReturn`/`thenThrow`. See
    /// ``CallPattern/thenAwaitCancellation()`` for the full contract.
    @discardableResult
    public func thenAwaitCancellation(returning value: Result) -> ConfiguredCall<Result> {
        recorder.requireReturnValueMatchesRuntimeType(
            value,
            for: recording.methodIndex
        )
        sequence.append(awaitCancellationAnswer(.success(value)), times: .unbounded)
        return configuredCall
    }

    /// Parks every matching invocation from here on until its task is
    /// cancelled, then throws `error`. This is terminal, like the unbounded
    /// `thenReturn`/`thenThrow`. See ``CallPattern/thenAwaitCancellation()``
    /// for the full contract.
    @discardableResult
    public func thenAwaitCancellation<Failure: Error>(
        throwing error: Failure
    ) -> ConfiguredCall<Result> {
        let method = requireRuntimeMethod()
        requireValidThrownError(error, for: method)
        sequence.append(awaitCancellationAnswer(.failure(error)), times: .unbounded)
        return configuredCall
    }
}
