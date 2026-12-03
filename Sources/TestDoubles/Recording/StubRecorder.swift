import InternalRuntimeContract
import Foundation

/// Records method calls and returns stubbed values.
/// Uses normal dispatch and task-local capture sessions shared by stubbing and
/// verification.
final class StubRecorder: @unchecked Sendable {
    /// Mutable policy is grouped so extensions cannot accidentally lock only
    /// one registry during an operation that must commit atomically.
    struct LockedPolicyState {
        var methodCatalog: ManualMethodCatalog
        var behaviorRegistry = StubBehaviorRegistry()
        var invocationLedger = InvocationLedger()
        var callStackCaptureLimit: Int?
        var unmatchedCallPolicy: UnmatchedCallPolicy = .trap
    }

    private var policy: LockedPolicyState
    private weak var runtimeResourceOwner: AnyObject?
    let allowsForwardingFallback: Bool
    private var configuredTestDoubleName: String?

    /// The recorder is the only owner of the lock protecting its policy state.
    /// Matcher predicates, handlers, and waiter resumes always run after the
    /// lock is released. Captor commits share the invocation commit so capture,
    /// recording, and queued-result reservation have one ordering point.
    private let lock = NSLock()

    init(
        methods: [RuntimeMethod],
        modifyDispatchDescriptors: [Int: RuntimeModifyDispatch] = [:],
        allowsForwardingFallback: Bool = false
    ) {
        policy = LockedPolicyState(
            methodCatalog: ManualMethodCatalog(
                methods: methods,
                modifyDispatchDescriptors: modifyDispatchDescriptors
            )
        )
        self.allowsForwardingFallback = allowsForwardingFallback
    }

    enum Mode {
        case normal
        case capturing
    }

    enum EventualCallCountResult {
        case satisfied
        case timedOut(actualCount: Int)
        case cancelled
    }

    enum AsyncDispatch {
        case placeholder
        case immediate(Result<Any, any Error>)
        case suspending(([Any]) async throws -> Any)
        case forwarding(RecordedCallToken)
    }

    enum PreparedDispatch {
        case placeholder
        case behavior(RecordedCallToken, StubEntry.Behavior)
        case forwarding(RecordedCallToken)
    }

    enum SelectedDispatch {
        case behavior(StubEntry.Behavior)
        case forwarding
        case fatal(message: String?)
    }

    var mode: Mode {
        StubCaptureCoordinator.isCapturing(self) ? .capturing : .normal
    }

    var testDoubleName: String? {
        lock.withLock { configuredTestDoubleName }
    }

    func nameTestDouble(_ name: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(
            trimmedName.isEmpty == false,
            "[TestDoubles] A test-double name must not be empty."
        )
        lock.withLock { configuredTestDoubleName = trimmedName }
    }

    func nameTestDoubleIfUnnamed(_ name: String) {
        lock.withLock {
            guard configuredTestDoubleName == nil else { return }
            configuredTestDoubleName = name
        }
    }

    /// Chooses how a call that no registration matched is answered.
    func setUnmatchedCallPolicy(_ policy: UnmatchedCallPolicy) {
        withLockedPolicy {
            $0.unmatchedCallPolicy = policy
        }
    }

    func captureCallStacks(maxFrames: Int) {
        precondition(
            maxFrames > 0,
            "[TestDoubles] A call-stack frame limit must be positive."
        )
        withLockedPolicy {
            $0.callStackCaptureLimit = maxFrames
        }
    }

    // MARK: - Method catalog and runtime resources

    func runtimeMethod(for index: Int) -> RuntimeMethod? {
        // Locked because a manual stub's first forwarding of a requirement
        // appends to the catalog while other invocations may be reading.
        withLockedPolicy { $0.methodCatalog.method(at: index) }
    }

    func modifyDispatchMethods(
        forGetterIndex getterIndex: Int
    ) -> (getter: RuntimeMethod, setter: RuntimeMethod)? {
        withLockedPolicy {
            $0.methodCatalog.modifyDispatchMethods(forGetterIndex: getterIndex)
        }
    }

    func returnValueMatchesRuntimeType(_ value: Any, for methodIndex: Int) -> Bool {
        guard let method = runtimeMethod(for: methodIndex) else { return false }
        guard case .associatedType = method.returnConvention else { return true }

        func matches<Expected>(_ type: Expected.Type) -> Bool {
            value is Expected
        }
        return _openExistential(method.returnType, do: matches)
    }

    func requireReturnValueMatchesRuntimeType(
        _ value: Any,
        for methodIndex: Int
    ) {
        guard returnValueMatchesRuntimeType(value, for: methodIndex) else {
            let expected =
                runtimeMethod(for: methodIndex).map {
                    String(reflecting: $0.returnType)
                } ?? "<missing method>"
            preconditionFailure(
                "[TestDoubles] Associated result must be \(expected), got \(type(of: value))."
            )
        }
    }

    func requireThrownErrorMatchesRuntimeType(
        _ error: any Error,
        for method: RuntimeMethod
    ) {
        guard let expectedType = method.typedErrorType else {
            return
        }

        func matches<Expected>(_ type: Expected.Type) -> Bool {
            error is Expected
        }
        guard _openExistential(expectedType, do: matches) else {
            fatalError(
                "[TestDoubles] Typed error must be \(expectedType), got \(type(of: error))."
            )
        }
    }

    func attachRuntimeResources(_ resources: AnyObject) {
        withLockedPolicy { _ in
            precondition(
                runtimeResourceOwner == nil,
                "[TestDoubles] Runtime resources may only be attached once."
            )
            runtimeResourceOwner = resources
        }
    }

    func makeRuntimePayload() -> AnyObject? {
        withLockedPolicy { _ in runtimeResourceOwner }
            .map { RuntimeStubFactory.makePayload(resources: $0) }
    }

    var hasLiveRuntimeResources: Bool {
        withLockedPolicy { _ in runtimeResourceOwner != nil }
    }

    // MARK: - Manual stub method interning

    /// Interns a manually-dispatched method, getter, or setter by identity.
    /// The visible signature remains the diagnostic name, while result type
    /// and effects keep legal Swift overloads in distinct recorder slots.
    func internManualMethod(
        signature: String,
        kind: ManualMethodKind,
        returnType: Any.Type,
        isAsync: Bool,
        isThrowing: Bool
    ) -> ManualMethod {
        internManualMethod(
            route: .implicit(signature),
            kind: kind,
            returnType: returnType,
            isAsync: isAsync,
            isThrowing: isThrowing
        )
    }

    /// Interns a manually-dispatched requirement using either its legacy
    /// printed signature or a typed route discriminator.
    func internManualMethod(
        route: ManualMethodRouteIdentity,
        kind: ManualMethodKind,
        returnType: Any.Type,
        isAsync: Bool,
        isThrowing: Bool
    ) -> ManualMethod {
        ManualMethod(
            descriptor: withLockedPolicy {
                $0.methodCatalog.internManualMethod(
                    route: route,
                    kind: kind.runtimeKind,
                    returnType: returnType,
                    isAsync: isAsync,
                    isThrowing: isThrowing
                )
            })
    }

    // MARK: - Capture lifecycle

    func captureCalls(_ operation: () -> Void) -> [RecordedCall] {
        StubCaptureCoordinator.capture(recorder: self, operation)
    }

    func captureCalls(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async -> Void
    ) async -> [RecordedCall] {
        await StubCaptureCoordinator.capture(
            recorder: self,
            isolation: isolation,
            operation
        )
    }

    @discardableResult
    func withLockedPolicy<Result, Failure: Error>(
        _ operation: (inout LockedPolicyState) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try operation(&policy)
    }

    /// Keep detached storage alive through unlock. Its values can run user
    /// deinitializers that read or change this recorder.
    @discardableResult
    func removeFromLockedPolicy<Removed>(_ remove: (inout LockedPolicyState) -> Removed) -> Removed {
        let removed = withLockedPolicy(remove)
        withExtendedLifetime(removed) {}
        return removed
    }

    func resumeWaiters(
        _ waiters: [InvocationLedgerWaiter],
        returning outcome: InvocationLedgerWaitOutcome
    ) {
        for waiter in waiters {
            waiter.timeoutTask?.cancel()
            waiter.resume(returning: outcome)
        }
    }
}
