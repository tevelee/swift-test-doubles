import Foundation

package struct ManualStubGenerator {
    package let protocolName: String
    package let source: String
    /// Protocols declared elsewhere, such as other files of the same module,
    /// whose requirements a refining protocol inherits.
    let knownProtocols: [String: SwiftProtocolDeclaration]

    package init(protocolName: String, source: String) {
        self.init(protocolName: protocolName, source: source, knownProtocols: [:])
    }

    init(
        protocolName: String,
        source: String,
        knownProtocols: [String: SwiftProtocolDeclaration]
    ) {
        self.protocolName = protocolName
        self.source = source
        self.knownProtocols = knownProtocols
    }

    package func render(
        importingTestDoubles: Bool = true,
        preservingSourceImports: Bool = true,
        additionalImports: [String] = []
    ) throws -> String {
        let declaration = try protocolDeclaration()
        let requirements = inheritedRequirements(of: declaration)
        let callables = try requirements.compactMap(ManualStubRequirement.init)
        let shape = ConformerShape(
            protocolName: protocolName,
            declaration: declaration,
            associatedTypes: requirements.compactMap(AssociatedTypeDeclaration.init),
            isClassBound: isClassBound(declaration)
        )
        let accessPrefix = restrictedAccessPrefix()
        var members = [
            "typealias StubbedProtocol = \(shape.existential)",
            compilerEvidenceMember(
                declaration: declaration,
                requirements: callables,
                allRequirementsAreCallable: requirements.count == callables.count,
                isGeneric: shape.isGeneric
            ),
            shape.storedStubMembers,
            "static func eraseToStubbedProtocol(_ conformer: \(shape.conformerType)) -> StubbedProtocol { conformer }"
        ]
        for requirement in callables {
            let member = try forwarder(for: requirement)
            members.append(shape.isolating(member, requirement: requirement.declaration))
        }
        var imports = preservingSourceImports ? sourceImportLines() : []
        imports += additionalImports.filter { imports.contains($0) == false }
        if importingTestDoubles, imports.contains("import TestDoubles") == false {
            imports.append("import TestDoubles")
        }
        let importBlock = imports.isEmpty ? "" : imports.joined(separator: "\n") + "\n\n"
        return """
            \(importBlock)\(accessPrefix)\(shape.declarationPrefix) \(shape.conformerName)\(shape.genericParameters): \(protocolName), AutomaticStubConformer {
                \(members.joined(separator: "\n\n    "))
            }

            \(accessPrefix)typealias \(protocolName)Stub\(shape.genericParameters) = CompiledStub<\(shape.conformerType)>
            """ + "\n"
    }

    private struct DescribedRequirement {
        let name: String
        let kind: String
        let expression: String?
    }

    private func compilerEvidenceMember(
        declaration: SwiftProtocolDeclaration,
        requirements: [ManualStubRequirement],
        allRequirementsAreCallable: Bool,
        isGeneric: Bool
    ) -> String {
        // Requirements that mention an associated type have no concrete
        // runtime description; they rely on runtime discovery.
        let described = requirements.flatMap(sourceRequirements).map { requirement in
            isGeneric
                ? DescribedRequirement(name: requirement.name, kind: requirement.kind, expression: nil)
                : requirement
        }
        let expressions = described.compactMap(\.expression)
        let hasCompleteDescription =
            allRequirementsAreCallable && expressions.count == described.count
            && declaration.inheritedTypeNames.allSatisfy {
                ["Actor", "AnyObject", "Sendable"].contains($0)
            }
        let actorReason = "Actor protocols require a genuine actor instance."
        let runtimeConstruction: String
        if declaration.inheritsActor {
            runtimeConstruction = ".unavailable(reason: \"\(actorReason)\")"
        } else if hasCompleteDescription {
            let expressions = expressions.map { "            \($0)" }
                .joined(separator: ",\n")
            runtimeConstruction = ".requirements([\n\(expressions)\n        ])"
        } else {
            runtimeConstruction = ".automaticDiscovery"
        }
        let support = described.enumerated().map { index, requirement in
            let runtimeEligibility: String
            if declaration.inheritsActor {
                runtimeEligibility = ".unavailable(reason: \"\(actorReason)\")"
            } else if requirement.expression != nil {
                runtimeEligibility = ".compilerDescribed"
            } else {
                runtimeEligibility = ".requiresRuntimeDiscovery"
            }
            return [
                "                StubRequirementSupport(",
                "                    declaringProtocol: \"\(protocolName)\",",
                "                    name: \"\(requirement.name)\",",
                "                    kind: .\(requirement.kind),",
                "                    declarationIndex: \(index),",
                "                    runtimeEligibility: \(runtimeEligibility),",
                "                    compiledEligibility: .compiledConformer",
                "                )"
            ].joined(separator: "\n")
        }.joined(separator: ",\n")
        // Generic types cannot declare static stored properties.
        let declarationLine =
            isGeneric
            ? "static var compilerEvidence: StubCompilerEvidence<StubbedProtocol> { StubCompilerEvidence("
            : "static let compilerEvidence: StubCompilerEvidence<StubbedProtocol> = StubCompilerEvidence("
        return [
            declarationLine,
            "        runtimeConstruction: \(runtimeConstruction),",
            "        compiledFallbackEligibility: .compiledConformer,",
            "        sourceSupport: StubSourceSupportReport(",
            "            protocolName: \"\(protocolName)\",",
            "            requirements: [",
            support,
            "            ]",
            "        )",
            isGeneric ? ") }" : ")"
        ].joined(separator: "\n")
    }

    private func sourceRequirements(_ requirement: ManualStubRequirement) -> [DescribedRequirement] {
        let canDescribe =
            requirement.isGeneric == false
            && isSafelySpelledType(requirement.result)
            && requirement.parameters.allSatisfy {
                isSafelySpelledType($0.type) && $0.type.hasPrefix("inout ") == false
            }
        let parameters = requirement.parameters.map { metatype($0.type) }.joined(separator: ", ")
        let prefix = parameters.isEmpty ? "" : "\(parameters), "
        let result = metatype(requirement.result)
        let effects = requirement.effects
        var options: [String] = []
        if let failure = effects.failureType {
            options.append("throwing: \(metatype(failure))")
        } else if effects.isThrowing {
            options.append("isThrowing: true")
        }
        if effects.isAsync { options.append("isAsync: true") }
        let suffix = options.isEmpty ? "" : ", \(options.joined(separator: ", "))"

        if requirement.kind == .method {
            return [
                DescribedRequirement(
                    name: requirement.name,
                    kind: "method",
                    expression: canDescribe ? ".method(\(prefix)returning: \(result)\(suffix))" : nil
                )
            ]
        }

        // Typed-throwing getters are forwarded with their declared error but
        // their exact runtime transport still requires discovery.
        let canDescribeAccessors = canDescribe && effects.failureType == nil
        let isSubscript = requirement.kind == .subscript
        let getter =
            isSubscript
            ? ".subscriptGetter(indexedBy: \(prefix)returning: \(result)\(suffix))"
            : ".getter(\(result)\(suffix))"
        var accessors = [
            DescribedRequirement(name: requirement.name, kind: "getter", expression: canDescribeAccessors ? getter : nil)
        ]
        if requirement.hasSetter {
            let setter =
                isSubscript
                ? ".subscriptSetter(indexedBy: \(prefix)assigning: \(result))"
                : ".setter(\(result))"
            accessors.append(
                DescribedRequirement(name: requirement.name, kind: "setter", expression: canDescribeAccessors ? setter : nil)
            )
        }
        return accessors
    }

    private func isSafelySpelledType(_ type: String) -> Bool {
        type.isEmpty == false
            && type.contains("...") == false
            && type.contains("=") == false
            && type.contains("@") == false
            && type.contains("Self") == false
            && type.contains("some ") == false
            && type.contains("each ") == false
            && type.hasPrefix("isolated ") == false
            && type.hasPrefix("borrowing ") == false
            && type.hasPrefix("consuming ") == false
    }

    private func metatype(_ type: String) -> String {
        type.hasPrefix("any ") || type.contains("->") || type.contains(" & ")
            ? "(\(type)).self"
            : "\(type).self"
    }

    private func restrictedAccessPrefix() -> String {
        let normalized = source.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if normalized.contains("fileprivate protocol \(protocolName)") {
            return "fileprivate "
        }
        if normalized.contains("private protocol \(protocolName)") {
            return "private "
        }
        return ""
    }

    private func sourceImportLines() -> [String] {
        var seen: Set<String> = []
        return source.split(separator: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard
                trimmed.hasPrefix("import ")
                    || trimmed.hasPrefix("@testable import ")
                    || trimmed.hasPrefix("@preconcurrency import ")
                    || trimmed.hasPrefix("@_exported import ")
            else {
                return nil
            }
            guard seen.insert(trimmed).inserted else { return nil }
            return trimmed
        }
    }

    private func protocolDeclaration() throws -> SwiftProtocolDeclaration {
        guard
            let declaration = SwiftProtocolDeclarationScanner(source: source)
                .declarations()
                .first(where: { $0.name == protocolName })
        else {
            throw ManualStubGeneratorError.protocolNotFound(protocolName)
        }
        return declaration
    }

}

func splitTopLevel(_ value: String, on separator: Character) -> [String] {
    var components = [String]()
    var current = ""
    var depth = 0
    var previous: Character?
    for character in value {
        defer { previous = character }
        switch character {
            case "(", "[", "<": depth += 1
            // The `>` of a function arrow closes nothing.
            case ">" where previous == "-": break
            case ")", "]", ">": depth -= 1
            default: break
        }
        if character == separator, depth == 0 {
            components.append(current)
            current = ""
        } else {
            current.append(character)
        }
    }
    if current.isEmpty == false { components.append(current) }
    return components
}

extension String {
    var requirements: [String] {
        var result = [String]()
        var current = ""
        var parentheses = 0
        var braces = 0
        for line in components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.isEmpty == false, trimmed.hasPrefix("//") == false else {
                continue
            }
            current += (current.isEmpty ? "" : " ") + trimmed
            parentheses += trimmed.filter { $0 == "(" }.count
            parentheses -= trimmed.filter { $0 == ")" }.count
            braces += trimmed.filter { $0 == "{" }.count
            braces -= trimmed.filter { $0 == "}" }.count
            if parentheses == 0, braces == 0 {
                result.append(current)
                current = ""
            }
        }
        return result
    }
}

package enum ManualStubGeneratorError: LocalizedError {
    case protocolNotFound(String)
    case unsupportedRequirement(requirement: String, reason: String)
    case duplicateProtocol(name: String, firstSource: String, secondSource: String)
    case noEligibleProtocols

    package var requirement: String? {
        switch self {
            case .protocolNotFound, .duplicateProtocol, .noEligibleProtocols:
                nil
            case .unsupportedRequirement(let requirement, _):
                requirement
        }
    }

    package var errorDescription: String? {
        switch self {
            case .protocolNotFound(let name):
                "could not find a complete protocol declaration for \(name)"
            case .unsupportedRequirement(let requirement, let reason):
                "cannot generate manual forwarding for `\(requirement)`: \(reason)"
            case .duplicateProtocol(let name, let firstSource, let secondSource):
                "found protocol \(name) in both \(firstSource) and \(secondSource)"
            case .noEligibleProtocols:
                "found no protocols whose requirements can be generated"
        }
    }
}
