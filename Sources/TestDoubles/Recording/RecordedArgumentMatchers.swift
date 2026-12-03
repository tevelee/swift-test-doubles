import InternalRuntimeContract

/// One invocation's pending matchers. A compiled forwarder knows the position
/// of each deferred argument, even when eager arguments include literals.
struct RecordedArgumentMatchers {
    struct DeferredArgument {
        let position: Int
        let matchers: [ParameterMatcher]
    }

    var eager: [ParameterMatcher] = []
    var calibrations: [RuntimeArgumentCalibration] = []
    var deferred: [DeferredArgument] = []

    var allMatchers: [ParameterMatcher] {
        deferred.isEmpty ? eager : eager + deferred.sorted { $0.position < $1.position }.flatMap(\.matchers)
    }

    func resolve(for method: RuntimeMethod?, name: String, arguments: [Any]) -> [ParameterMatcher] {
        let deferredByPosition = deferredMatchers(in: arguments.indices, name: name)
        let isVariadic = method?.argumentIsVariadic.contains(true) == true
        var positional = eager
        if isVariadic, let method, positional.isEmpty == false {
            positional = variadicMatchers(from: positional, arguments: arguments, method: method)
        }
        let matcherCount = positional.count + deferredByPosition.count
        if matcherCount == arguments.count {
            // Swift evaluated the eager matchers in source order. Inserting
            // each known position restores the order of the whole call.
            for (position, matcher) in deferredByPosition.sorted(by: { $0.key < $1.key }) {
                positional.insert(matcher, at: position)
            }
            if method?.kind == .setter, positional.count > 1, let value = positional.last {
                // A subscript setter witness receives the new value first.
                return [value] + positional.dropLast()
            }
            return positional
        }
        if method?.argumentIsAutoclosure.contains(true) == true {
            fatalError(
                "[TestDoubles] Recording \(name) has an @autoclosure argument whose "
                    + "Match expression was not captured. An @autoclosure defers its "
                    + "body until the implementation invokes it, after TestDoubles must "
                    + "record the call. Create a closure-typed Match expression before "
                    + "the invocation inside the recording closure, then invoke that matcher "
                    + "inside the autoclosure. For example, declare a closure placeholder "
                    + "and `let matcher = Match.any(using: placeholder)` before returning "
                    + "$0.requirement(matcher())."
            )
        }
        guard matcherCount > 0 else { return [] }
        if isVariadic == false,
            let resolved = mixedLiteralMatchers(arguments: arguments, deferredByPosition: deferredByPosition)
        {
            return resolved
        }
        let variadicGuidance =
            isVariadic
            ? " A variadic parameter is one array at runtime; write one Match expression for each element in the recorded call, or end the elements with Match.anyVariadic() to accept any number of further elements."
            : ""
        fatalError(
            "[TestDoubles] Recording \(name) used \(matcherCount) Match expression(s) for "
                + "\(arguments.count) argument(s), but their positions could not be determined safely. "
                + "Rewrite each pinned literal with Match.equal(_:) or Match.identical(to:) so "
                + "every argument has an explicit Match expression.\(variadicGuidance)"
        )
    }

    private func deferredMatchers(in indices: Range<Int>, name: String) -> [Int: ParameterMatcher] {
        var positions = Set<Int>()
        var matchers: [Int: ParameterMatcher] = [:]
        for argument in deferred {
            guard indices.contains(argument.position), positions.insert(argument.position).inserted else {
                fatalError("[TestDoubles] Recording \(name) received an invalid or repeated deferred argument position \(argument.position).")
            }
            guard argument.matchers.count <= 1 else {
                fatalError("[TestDoubles] Recording \(name) used multiple Match expressions for deferred argument \(argument.position).")
            }
            // An empty group can forward a matcher that was evaluated before
            // the call. Leave that position available for eager inference.
            matchers[argument.position] = argument.matchers.first
        }
        return matchers
    }

    /// Infer eager positions only within the slots left open by the forwarder.
    /// Each assignment must be unique before any matcher can be installed.
    private func mixedLiteralMatchers(
        arguments: [Any],
        deferredByPosition: [Int: ParameterMatcher]
    ) -> [ParameterMatcher]? {
        guard eager.count == calibrations.count else { return nil }

        let candidates = calibrations.map { calibration in
            arguments.indices.filter {
                deferredByPosition[$0] == nil && calibration.matchesPlaceholderBytes(of: arguments[$0])
            }
        }
        guard candidates.allSatisfy({ $0.isEmpty == false }) else { return nil }

        func completeAssignment(
            excluding excludedEdge: (matcher: Int, argument: Int)? = nil
        ) -> [Int]? {
            var argumentOwners = [Int?](repeating: nil, count: arguments.count)

            func assign(_ matcherIndex: Int, visited: inout Set<Int>) -> Bool {
                for argumentIndex in candidates[matcherIndex] {
                    if excludedEdge?.matcher == matcherIndex,
                        excludedEdge?.argument == argumentIndex
                    {
                        continue
                    }
                    guard visited.insert(argumentIndex).inserted else { continue }
                    if let currentOwner = argumentOwners[argumentIndex] {
                        guard assign(currentOwner, visited: &visited) else { continue }
                    }
                    argumentOwners[argumentIndex] = matcherIndex
                    return true
                }
                return false
            }

            for matcherIndex in eager.indices {
                var visited = Set<Int>()
                guard assign(matcherIndex, visited: &visited) else { return nil }
            }

            var assignment = [Int](repeating: -1, count: eager.count)
            for (argumentIndex, matcherIndex) in argumentOwners.enumerated() {
                if let matcherIndex {
                    assignment[matcherIndex] = argumentIndex
                }
            }
            return assignment
        }

        guard let positions = completeAssignment() else { return nil }
        for (matcherIndex, argumentIndex) in positions.enumerated() {
            if completeAssignment(
                excluding: (matcher: matcherIndex, argument: argumentIndex)
            ) != nil {
                return nil
            }
        }

        var resolved = deferredByPosition
        for (matcher, argumentIndex) in zip(eager, positions) {
            resolved[argumentIndex] = matcher
        }
        return arguments.indices.map { resolved[$0] ?? literalMatcher(for: arguments[$0]) }
    }

    private func variadicMatchers(
        from matchers: [ParameterMatcher],
        arguments: [Any],
        method: RuntimeMethod
    ) -> [ParameterMatcher] {
        guard arguments.count == method.arguments.count else { return matchers }

        var sourceIndex = matchers.startIndex
        var grouped: [ParameterMatcher] = []
        for (argument, isVariadic) in zip(arguments, method.argumentIsVariadic) {
            guard isVariadic else {
                guard sourceIndex < matchers.endIndex else { return matchers }
                grouped.append(matchers[sourceIndex])
                sourceIndex += 1
                continue
            }

            let elements = Mirror(reflecting: argument).children
            let endIndex = sourceIndex + elements.count
            guard endIndex <= matchers.endIndex else { return matchers }
            grouped.append(
                VariadicElementsMatcher(
                    elements: Array(matchers[sourceIndex ..< endIndex])
                )
            )
            sourceIndex = endIndex
        }
        return sourceIndex == matchers.endIndex ? grouped : matchers
    }
}

extension RuntimeArgumentCalibration {
    fileprivate func matchesPlaceholderBytes(of argument: Any) -> Bool {
        if type == FunctionPlaceholderCalibration.self {
            return RuntimeStubFactory.isFunctionType(Swift.type(of: argument))
        }
        func matches<Value>(_ value: Value) -> Bool {
            guard let expected = bytes(for: Value.self) else { return false }
            return withUnsafeBytes(of: value) { Array($0) } == expected
        }
        return _openExistential(argument, do: matches)
    }
}
