/// The visible protocol declarations used to generate a single conformer.
struct ProtocolRefinement {
    let declaration: SwiftProtocolDeclaration
    private(set) var requirementGroups: [(declaringProtocol: String, callables: [ManualStubRequirement])] = []
    private(set) var witnesses: [(requirement: ManualStubRequirement, globalActor: String?)] = []
    private(set) var hasGlobalActorConstraint = false
    private(set) var associatedTypes: [AssociatedTypeDeclaration] = []
    private(set) var allRequirementsAreCallable = true
    private(set) var isComplete = true
    private(set) var inheritsActor = false
    private(set) var isClassBound = false

    init(protocolName: String, source: String, knownProtocols: [String: SwiftProtocolDeclaration]) throws {
        let local = SwiftProtocolDeclarationScanner(source: source).declarations()
        guard let declaration = local.first(where: { $0.name == protocolName }) else {
            throw ManualStubGeneratorError.protocolNotFound(protocolName)
        }
        self.declaration = declaration
        let visible = knownProtocols.merging(local.map { ($0.name, $0) }, uniquingKeysWith: { _, local in local })

        // Swift infers a protocol's isolation from its direct parents when they
        // supply a single global actor. An explicit isolation takes precedence.
        var resolved: Set<String> = []
        var globalActors: [String: String] = [:]
        func globalActor(of node: SwiftProtocolDeclaration) -> String? {
            guard resolved.insert(node.name).inserted else { return globalActors[node.name] }
            if node.isNonisolated { return nil }
            let actor: String?
            if let declared = node.globalActor {
                actor = declared
            } else {
                let parents = node.inheritedTypeNames.compactMap { visible[$0] }
                let inherited = Set(parents.compactMap(globalActor(of:)))
                actor = inherited.count == 1 ? inherited.first : nil
            }
            globalActors[node.name] = actor
            return actor
        }

        var pending = [declaration]
        var visited: Set<String> = []
        var witnessIndices: [String: Int] = [:]
        var emittedAssociatedTypes: Set<String> = []
        while pending.isEmpty == false {
            let next = pending.removeFirst()
            guard visited.insert(next.name).inserted else { continue }

            let ownerIsolation = globalActor(of: next)
            if ownerIsolation != nil { hasGlobalActorConstraint = true }
            var callables: [ManualStubRequirement] = []
            for sourceRequirement in next.body.requirements {
                if let callable = try ManualStubRequirement(sourceRequirement) {
                    // Independent declarations can share a Swift witness. Each still
                    // has its own identity in its declaring protocol's support report.
                    callables.append(callable)
                    if let index = witnessIndices[sourceRequirement] {
                        // A single witness shared by differently isolated parents
                        // can satisfy all of them when its implementation is nonisolated.
                        if witnesses[index].globalActor != ownerIsolation { witnesses[index].globalActor = nil }
                    } else {
                        witnessIndices[sourceRequirement] = witnesses.count
                        witnesses.append((callable, ownerIsolation))
                    }
                } else {
                    allRequirementsAreCallable = false
                    if let associatedType = AssociatedTypeDeclaration(sourceRequirement),
                        emittedAssociatedTypes.insert(sourceRequirement).inserted
                    {
                        associatedTypes.append(associatedType)
                    }
                }
            }
            requirementGroups.append((next.name, callables))

            for parent in next.inheritedTypeNames {
                if let visibleParent = visible[parent] {
                    pending.append(visibleParent)
                    continue
                }
                switch parent {
                    case "Actor", "Swift.Actor", "_Concurrency.Actor": inheritsActor = true
                    case "AnyObject", "Swift.AnyObject", "class": isClassBound = true
                    case "Sendable", "Swift.Sendable": break
                    default: isComplete = false
                }
            }
        }
    }
}
