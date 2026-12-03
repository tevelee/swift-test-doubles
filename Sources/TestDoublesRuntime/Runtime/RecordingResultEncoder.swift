import InternalRuntimeContract

/// Encodes the temporary result selected by the recording endpoint.
package enum RecordingResultEncoder {
    package static func encode(
        for method: MethodDescriptor,
        arguments: [Any],
        endpoint: any RuntimeInvocationEndpoint,
        genericParameterTypes: [Any.Type],
        into frame: TrampolineCallFrame
    ) {
        let generic = genericResult(
            method.returnConvention,
            genericParameterTypes: genericParameterTypes
        )
        let result = endpoint.recordingResult(
            at: method.index,
            returning: generic?.type ?? method.returnType,
            matchingArgument: matchingArgument(for: method, genericIndex: generic?.index, arguments: arguments)
        )
        switch result {
            case .payload:
                DependentResultEncoder.encodePayload(
                    for: method,
                    endpoint: endpoint,
                    into: frame
                )

            case .nilPayload:
                DependentResultEncoder.encodeOptionalPayload(
                    .nilPayload,
                    for: method,
                    endpoint: endpoint,
                    into: frame
                )

            case .value(let value):
                encode(value, for: method, genericType: generic?.type, into: frame)

            case .unavailable:
                // Preserve the empty register result used for opaque scalar
                // recording. Indirect storage must always be initialized.
                if generic == nil, method.compilerStructuralResultPlan == nil,
                    case .integer = method.returnLayout
                {
                    frame.zeroReturn()
                } else {
                    fatalError(unsupportedPlaceholderMessage(for: method))
                }
        }
    }

    /// Reuse a decoded input for a dependent result when there is no configured
    /// placeholder for the caller's concrete type.
    private static func matchingArgument(
        for method: MethodDescriptor,
        genericIndex: Int?,
        arguments: [Any]
    ) -> Any? {
        let index: Int?
        if let genericIndex, method.returnConvention == .methodGenericParameter(index: genericIndex) {
            index = method.arguments.firstIndex { $0.value.convention == method.returnConvention }
        } else if genericIndex == nil, method.returnLayout == .indirect,
            isRuntimeExistentialType(method.returnType)
        {
            index = method.arguments.firstIndex { $0.value.type == method.returnType }
        } else {
            return nil
        }
        guard let index, arguments.indices.contains(index) else { return nil }
        return arguments[index]
    }

    private static func encode(
        _ value: Any,
        for method: MethodDescriptor,
        genericType: Any.Type?,
        into frame: TrampolineCallFrame
    ) {
        if let runtimeType = genericType {
            RuntimeValueTransport.encodeReturn(
                value,
                expectedType: runtimeType,
                layout: method.returnLayout,
                context: method.name,
                isAsync: method.isAsync,
                into: frame
            )
        } else if let plan = method.compilerStructuralResultPlan {
            RuntimeValueTransport.encodeStructuralReturn(
                value,
                expectedType: method.returnType,
                plan: plan,
                transport: RuntimeResultTransportPlan(
                    resultType: method.returnType,
                    resultTransportEvidenceCatalog:
                        method.compilerResultTransportEvidenceCatalog
                ),
                context: method.name,
                into: frame
            )
        } else {
            DependentResultEncoder.encode(value, for: method, into: frame)
        }
    }

    private static func genericResult(
        _ convention: WitnessValueConvention,
        genericParameterTypes: [Any.Type]
    ) -> (index: Int, type: Any.Type)? {
        let index: Int
        let isOptional: Bool
        switch convention {
            case .methodGenericParameter(let value):
                index = value
                isOptional = false
            case .classMethodGenericParameter(let value):
                index = value
                isOptional = false
            case .optionalMethodGenericParameter(let value):
                index = value
                isOptional = true
            default:
                return nil
        }
        precondition(
            genericParameterTypes.indices.contains(index),
            "[TestDoubles] Missing recording metadata for requirement-level generic parameter \(index)."
        )
        let type = genericParameterTypes[index]
        return (
            index,
            isOptional
                ? RuntimeValueTransport.optionalType(wrapping: type)
                : type
        )
    }

    private static func unsupportedPlaceholderMessage(
        for method: MethodDescriptor
    ) -> String {
        "[TestDoubles] Stub cannot synthesize a recording result for \(method.returnType). "
            + "Pass a valid value with when(returning:_:) or verify(_:returning:_:) "
            + "for \(method.name)."
    }
}
