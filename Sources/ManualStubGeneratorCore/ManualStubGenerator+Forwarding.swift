import Foundation

/// Method forwarding, including deferred, borrowed, and rethrowing arguments.
extension ManualStubGenerator {
    func forwarder(for requirement: ManualStubRequirement) throws -> String {
        let effects = requirement.effects
        let body = try forwardingBody(for: requirement, effects: effects)
        if requirement.kind == .method || (!requirement.hasSetter && !effects.isAsync && !effects.isThrowing) {
            return "\(requirement.declaration) { \(body) }"
        }

        let getter = ["get", effects.isAsync ? "async" : nil, effects.throwsClause]
            .compactMap { $0 }
            .joined(separator: " ")
        var accessors = ["\(getter) { \(body) }"]
        if requirement.hasSetter {
            let setter = try forwardingBody(for: requirement, effects: .init(), additionalArguments: ["newValue"])
            accessors.append("set { \(setter) }")
        }
        return "\(requirement.declaration) { \(accessors.joined(separator: " ")) }"
    }

    private func forwardingBody(
        for requirement: ManualStubRequirement,
        effects: ManualStubRequirement.Effects,
        additionalArguments: [String] = []
    ) throws -> String {
        let parameters = requirement.parameters
        let borrowed = parameters.filter { $0.borrowedClosure != nil }
        if borrowed.contains(where: { $0.borrowedClosure?.globalActor != nil }) {
            throw ManualStubGeneratorError.unsupportedRequirement(
                requirement: requirement.declaration,
                reason: "a nonescaping closure parameter isolated to a global actor cannot be lent to the stub"
            )
        }
        let isRethrowing = effects.isRethrowing
        let rethrowsOnlyFromAutoclosures =
            isRethrowing && borrowed.isEmpty
            && parameters.contains { $0.autoclosure?.isThrowing == true }
        if isRethrowing, borrowed.isEmpty, rethrowsOnlyFromAutoclosures == false {
            throw ManualStubGeneratorError.unsupportedRequirement(
                requirement: requirement.declaration,
                reason: "a rethrows requirement needs a nonescaping closure parameter to rethrow from"
            )
        }
        let arguments = parameters.enumerated().map { index, parameter in
            forwardedArgument(parameter, at: index)
        }
        // Only the autoclosure can throw, so the forwarded call itself must
        // not: a configured error could reach a caller that passed a
        // nonthrowing expression.
        let isAsync = effects.isAsync
        let isThrowing = effects.isThrowing && !rethrowsOnlyFromAutoclosures
        let method = isThrowing ? "throwingCall" : "call"
        let callPrefix = [isThrowing ? "try" : nil, isAsync ? "await" : nil].compactMap { $0 }
        let throwingArgument = effects.failureType.map { ["throwing: \($0).self"] } ?? []
        let forwardedArguments = (arguments + additionalArguments + throwingArgument).joined(separator: ", ")
        var invocation = (callPrefix + ["stub.\(method)(\(forwardedArguments))"]).joined(separator: " ")
        guard borrowed.isEmpty == false else { return invocation }

        if isRethrowing {
            let borrows = borrowed.map { "\($0.local)Borrow" }.joined(separator: ", ")
            let prefix = isAsync ? "try await" : "try"
            invocation =
                "\(prefix) stub.rethrowingCall(borrowing: \(borrows)) { \(invocation) }"
        }
        var lines = borrowed.flatMap { parameter in
            [
                "let \(parameter.local)Borrow = BorrowedClosure(\(parameter.local), parameter: \"\(parameter.local)\")",
                "defer { \(parameter.local)Borrow.end() }"
            ]
        }
        lines += borrowed.map { parameter in
            "let \(parameter.local)Proxy = \(proxyClosure(for: parameter))"
        }
        lines.append("return \(invocation)")
        var body = lines.joined(separator: "; ")
        let effectPrefix = [isThrowing ? "try" : nil, isAsync ? "await" : nil]
            .compactMap { $0 }
            .joined(separator: " ")
        let typedFailure = effects.failureType.map { " throws(\($0))" } ?? ""
        for parameter in borrowed.reversed() {
            let call = "withoutActuallyEscaping(\(parameter.local)) { \(parameter.local)\(typedFailure) in \(body) }"
            body = effectPrefix.isEmpty ? call : "\(effectPrefix) \(call)"
            if parameter.local != borrowed.first?.local {
                body = "return \(body)"
            }
        }
        return body
    }

    private func forwardedArgument(_ parameter: ManualStubRequirement.Parameter, at position: Int) -> String {
        if let autoclosure = parameter.autoclosure {
            let method = autoclosure.isAsync ? "deferredAsyncArgument" : "deferredArgument"
            let prefix = [autoclosure.isThrowing ? "try" : nil, autoclosure.isAsync ? "await" : nil]
                .compactMap { $0 }
                .joined(separator: " ")
            let call = "stub.\(method)(at: \(position), \(parameter.local))"
            return prefix.isEmpty ? call : "\(prefix) \(call)"
        }
        if parameter.borrowedClosure != nil {
            return "\(parameter.local)Proxy"
        }
        if parameter.type.hasPrefix("some ") {
            return "\(parameter.local) as any \(parameter.type.dropFirst("some ".count))"
        }
        return parameter.type.hasPrefix("inout ") ? "&\(parameter.local)" : parameter.local
    }

    /// An escaping closure with the parameter's signature that calls through
    /// its borrow.
    private func proxyClosure(for parameter: ManualStubRequirement.Parameter) -> String {
        guard let function = parameter.borrowedClosure else { return parameter.local }
        let names = function.parameters.indices.map { "p\($0)" }
        let declarations = zip(names, function.parameters).map { "\($0): \($1)" }
            .joined(separator: ", ")
        let arguments = zip(names, function.parameters).map { name, type in
            type.hasPrefix("inout ") ? "&\(name)" : name
        }.joined(separator: ", ")
        let effects = [function.isAsync ? "async" : nil, function.throwsClause]
            .compactMap { $0 }
            .joined(separator: " ")
        let effectSuffix = effects.isEmpty ? "" : " \(effects)"
        let callPrefix = [function.isThrowing ? "try" : nil, function.isAsync ? "await" : nil]
            .compactMap { $0 }
            .joined(separator: " ")
        let invoke = callPrefix.isEmpty ? "function(\(arguments))" : "\(callPrefix) function(\(arguments))"
        let borrow =
            callPrefix.isEmpty
            ? "\(parameter.local)Borrow { (function)\(effectSuffix) -> \(function.result) in \(invoke) }"
            : "\(callPrefix) \(parameter.local)Borrow { (function)\(effectSuffix) -> \(function.result) in \(invoke) }"
        let attributes = function.attributes.filter { $0 == "@Sendable" }
        let attributePrefix = attributes.isEmpty ? "" : attributes.joined(separator: " ") + " "
        return "{ \(attributePrefix)(\(declarations))\(effectSuffix) -> \(function.result) in \(borrow) }"
    }
}
