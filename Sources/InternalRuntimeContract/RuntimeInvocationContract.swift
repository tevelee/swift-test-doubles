/// A runtime-decoded invocation routed to the public semantic endpoint.
/// `slot` is a dense dispatch identity, not a witness-table index -- the
/// endpoint resolves it against its own method catalog.
package struct RuntimeInvocationRequest: @unchecked Sendable {
    package let slot: Int
    package let arguments: [Any]

    package init(slot: Int, arguments: [Any]) {
        self.slot = slot
        self.arguments = arguments
    }
}

/// The recorder slots paired by a `_modify` accessor.
package struct RuntimeModifyDispatch: Sendable {
    package let getterSlot: Int
    package let setterSlot: Int

    package init(getterSlot: Int, setterSlot: Int) {
        self.getterSlot = getterSlot
        self.setterSlot = setterSlot
    }
}

/// Encodes a generated runtime payload as a dependent result.
package enum RuntimeDependentResult: Sendable {
    case payload
    case nilPayload
}

/// A temporary result selected while a requirement is being recorded.
package enum RuntimeRecordingResult: @unchecked Sendable {
    case payload
    case nilPayload
    case value(Any)
    case unavailable
}

/// An opaque generated-value payload, used only to preserve dynamic-`Self`
/// identities during recording. Storage and owned resources stay
/// implementation details of the ABI runtime.
package protocol RuntimePayload: AnyObject {}

/// The endpoint mode used to select borrowed or consuming argument decoding.
package enum RuntimeInvocationMode: Sendable {
    case normal
    case capturing
}

/// Raw bytes of one top-level matcher placeholder before the caller applies
/// the concrete argument convention.
///
/// The ABI runtime compares this independent observation with alternate raw
/// call-frame transports before it constructs any typed value. Swift can
/// implicitly inject the generic matcher result through optional layers after
/// this value is captured; the calibration preserves enough type information
/// to reproduce those bytes without asking the public matcher layer to
/// participate in ABI transport.
package struct RuntimeArgumentCalibration: @unchecked Sendable {
    package let type: Any.Type
    package let bytes: [UInt8]
    private let promotedBytes: (Any.Type) -> [UInt8]?

    package init<T>(placeholder: borrowing T) {
        type = T.self
        bytes = withUnsafeBytes(of: placeholder) { Array($0) }
        let value: Any = copy placeholder
        promotedBytes = { expectedType in
            optionalPromotionBytes(
                value,
                baseType: T.self,
                expectedType: expectedType
            )
        }
    }

    package func bytes(for expectedType: Any.Type) -> [UInt8]? {
        if ObjectIdentifier(type) == ObjectIdentifier(expectedType) {
            return bytes
        }
        return promotedBytes(expectedType)
    }
}

/// Runtime operations needed to inject a matcher placeholder through optional
/// layers whose concrete wrapped types are known only from requirement
/// metadata.
private protocol RuntimeOptionalType {
    static var runtimeWrappedType: Any.Type { get }
    static func injectRuntimeOptional(_ value: Any) -> Any?
}

extension Optional: RuntimeOptionalType {
    fileprivate static var runtimeWrappedType: Any.Type { Wrapped.self }

    fileprivate static func injectRuntimeOptional(_ value: Any) -> Any? {
        guard let wrapped = value as? Wrapped else { return nil }
        return Self.some(wrapped)
    }
}

private func optionalPromotionBytes<T>(
    _ value: Any,
    baseType: T.Type,
    expectedType: Any.Type
) -> [UInt8]? {
    var optionalLayers: [any RuntimeOptionalType.Type] = []
    var wrappedType = expectedType
    while ObjectIdentifier(wrappedType) != ObjectIdentifier(baseType),
        let optional = wrappedType as? any RuntimeOptionalType.Type
    {
        optionalLayers.append(optional)
        wrappedType = optional.runtimeWrappedType
    }
    guard optionalLayers.isEmpty == false,
        ObjectIdentifier(wrappedType) == ObjectIdentifier(baseType)
    else {
        return nil
    }

    var promoted = value
    for optional in optionalLayers.reversed() {
        guard let injected = optional.injectRuntimeOptional(promoted) else {
            return nil
        }
        promoted = injected
    }
    return _openExistential(promoted, do: rawValueBytes)
}

private func rawValueBytes<T>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value) { Array($0) }
}

/// A behavior selected by the public semantic layer after recording the call.
package enum RuntimeDispatchBehavior: @unchecked Sendable {
    case fixed(Result<Any, any Error>)
    case immediate(([Any]) throws -> Any)
    case suspending(([Any]) async throws -> Any)
}

/// Recorder-local identity for one invocation whose forwarding completion is
/// reported by the ABI runtime.
package struct RuntimeInvocationToken: Sendable {
    package let id: UInt64

    package init(id: UInt64) {
        self.id = id
    }
}

/// A completion payload reported by the ABI runtime after the result has
/// crossed its ownership boundary.
package enum RuntimeInvocationOutcome: @unchecked Sendable {
    case returned(Any)
    case threw(any Error)
    case unavailable
}

/// The public layer's synchronous dispatch selection.
package enum RuntimePreparedDispatch: @unchecked Sendable {
    case recording
    case behavior(RuntimeInvocationToken, RuntimeDispatchBehavior)
    case forwarding(RuntimeInvocationToken)
}

/// The public layer's asynchronous dispatch selection.
package enum RuntimeAsyncDispatch: @unchecked Sendable {
    case recording
    case immediate(Result<Any, any Error>)
    case suspending(([Any]) async throws -> Any)
    case forwarding(RuntimeInvocationToken)
}

/// Semantic policy invoked by the ABI runtime. Transports only dispatch
/// slots and boxed Swift values; metadata, ABI plans, and frame storage stay
/// implementation details of `TestDoublesRuntime`.
package protocol RuntimeInvocationEndpoint: AnyObject, Sendable {
    /// Returns one positional placeholder observation per visible argument
    /// while a `when`/`verify` call is being captured. An empty array means the
    /// recording used literals rather than matchers.
    func recordingArgumentCalibrations(
        at slot: Int
    ) -> [RuntimeArgumentCalibration]

    func prepareDispatch(
        _ request: RuntimeInvocationRequest
    ) -> RuntimePreparedDispatch

    func prepareAsyncDispatch(
        _ request: RuntimeInvocationRequest
    ) -> RuntimeAsyncDispatch

    /// Marks an invocation delegated to a forwarding target as complete.
    ///
    /// The ABI transport owns the target call and therefore is the only layer
    /// that can report its completion boundary reliably.
    func completeForwardedInvocation(_ token: RuntimeInvocationToken)

    /// Marks a configured invocation complete with the result representation
    /// available at the ABI boundary.
    func completeInvocation(
        _ token: RuntimeInvocationToken,
        outcome: RuntimeInvocationOutcome
    )

    var invocationMode: RuntimeInvocationMode { get }

    func modifyDispatch(
        forGetterSlot getterSlot: Int
    ) -> RuntimeModifyDispatch?

    func rejectInvocation(at slot: Int) -> Never

    func methodName(at slot: Int) -> String

    func recordingAccessorResult(at slot: Int) -> Any

    func dispatchTyped<Result>(
        _ request: RuntimeInvocationRequest,
        as resultType: Result.Type
    ) throws -> Result

    /// Receives the runtime resource owner after witness publication and
    /// before a fabricated existential commits its witness identities.
    ///
    /// The contract uses `AnyObject` so the public semantic layer can retain
    /// the owner without importing ABI resource types.
    func runtimeResourcesDidPublish(_ resources: AnyObject)

    func runtimePayload() -> AnyObject?

    func dependentResult(
        for result: Any,
        at slot: Int
    ) -> RuntimeDependentResult

    /// Selects the temporary result for a recording. The runtime supplies the
    /// resolved result type and any matching generic or existential argument.
    func recordingResult(
        at slot: Int,
        returning type: Any.Type,
        matchingArgument: Any?
    ) -> RuntimeRecordingResult
}
