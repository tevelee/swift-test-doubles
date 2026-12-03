import Foundation

/// Source facts shared by compiler evidence and the compiled conformer's forwarder.
struct ManualStubRequirement {
    enum Kind { case method, property, `subscript` }

    let kind: Kind
    let declaration: String
    let name: String
    let parameters: [Parameter]
    let result: String
    let effects: Effects
    let hasSetter: Bool
    let isGeneric: Bool
    let declaresIsolation: Bool

    init?(_ source: String) throws {
        let tokens = SwiftSourceLexer(source: source).tokens()
        guard let keyword = tokens.firstIndex(where: { ["associatedtype", "func", "var", "subscript", "init"].contains($0.text) }),
            tokens[keyword].text != "associatedtype"
        else { return nil }

        func unsupported(_ reason: String) -> ManualStubGeneratorError {
            .unsupportedRequirement(requirement: source, reason: reason)
        }

        let modifiers = tokens[..<keyword]
        declaresIsolation =
            modifiers.contains { $0.text == "nonisolated" }
            || zip(modifiers, modifiers.dropFirst()).contains { prefix, name in
                prefix.text == "@" && name.text.hasSuffix("Actor")
            }
        if modifiers.contains(where: { $0.text == "static" || $0.text == "class" }) {
            throw unsupported("static requirements need shared process state and are unsafe in parallel tests")
        }
        switch tokens[keyword].text {
            case "func": kind = .method
            case "var": kind = .property
            case "subscript": kind = .subscript
            default:
                throw unsupported("initializer requirements need shared process state and are unsafe in parallel tests")
        }

        let afterKeyword = tokens[tokens.index(after: keyword)...]
        var suffix: ArraySlice<SwiftSourceLexer.Token>
        if kind == .property {
            guard let colon = afterKeyword.firstIndex(where: { $0.text == ":" }) else {
                throw unsupported("the property declaration could not be parsed")
            }
            name = source[tokens[keyword].range.upperBound ..< tokens[colon].range.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            parameters = []
            isGeneric = false
            suffix = tokens[(colon + 1)...]
        } else {
            guard let opening = afterKeyword.firstIndex(where: { $0.text == "(" }),
                let closing = afterKeyword.closingParen(at: opening)
            else {
                throw unsupported("the \(kind == .method ? "function" : "subscript") declaration could not be parsed")
            }
            let fullName = source[tokens[keyword].range.upperBound ..< tokens[opening].range.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            isGeneric = fullName.contains("<")
            let parameterText = source[tokens[opening].range.upperBound ..< tokens[closing].range.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            parameters = try splitTopLevel(parameterText, on: ",").map { declaration in
                guard let parameter = Parameter(declaration) else {
                    throw unsupported("a parameter declaration could not be parsed")
                }
                return parameter
            }
            let baseName = fullName.prefix { $0 != "<" }
            let labels = parameters.map { "\($0.label):" }.joined()
            name = kind == .subscript ? "subscript" : "\(baseName)(\(labels))"
            suffix = tokens[(closing + 1)...]
        }

        if kind == .method {
            declaration = source
            hasSetter = false
            effects = Effects(consuming: &suffix, in: source)
        } else {
            guard let brace = suffix.firstIndex(where: { $0.text == "{" }),
                let end = suffix.lastIndex(where: { $0.text == "}" }), brace < end
            else { throw unsupported("the accessor declaration could not be parsed") }

            declaration = source[..<tokens[brace].range.lowerBound].trimmingCharacters(in: .whitespaces)
            var accessors = suffix[(brace + 1) ..< end]
            var getter: Effects?
            var setter = false
            // Accessor attributes and typed errors may contain the words get or set.
            while let token = accessors.first {
                if token.text == "(", let closing = accessors.closingParen(at: accessors.startIndex) {
                    accessors = accessors[(closing + 1)...]
                } else {
                    accessors = accessors.dropFirst()
                    if token.text == "get" { getter = Effects(consuming: &accessors, in: source) }
                    if token.text == "set" { setter = true }
                }
            }
            guard let getter else { throw unsupported("the getter declaration could not be parsed") }
            hasSetter = setter
            effects = getter
            suffix = suffix[..<brace]
        }

        if kind != .property {
            if suffix.starts(with: ["-", ">"], by: { $0.text == $1 }) {
                suffix = suffix.dropFirst(2)
            } else if kind == .method {
                result = "Void"
                return
            } else {
                throw unsupported("the subscript declaration could not be parsed")
            }
        }
        let resultTokens = suffix.prefix { $0.text != "where" }
        guard let first = resultTokens.first, let last = resultTokens.last else {
            throw unsupported("the result type could not be parsed")
        }
        result = String(source[first.range.lowerBound ..< last.range.upperBound])
    }

    struct Effects {
        var isAsync = false
        var throwsClause: String?
        var failureType: String?

        var isThrowing: Bool { throwsClause != nil }
        var isRethrowing: Bool { throwsClause == "rethrows" }

        init() {}

        init(consuming tokens: inout ArraySlice<SwiftSourceLexer.Token>, in source: String) {
            if tokens.first?.text == "async" {
                isAsync = true
                tokens = tokens.dropFirst()
            }
            guard let keyword = tokens.first, keyword.text == "throws" || keyword.text == "rethrows" else { return }
            throwsClause = keyword.text
            tokens = tokens.dropFirst()
            if let opening = tokens.first, opening.text == "(",
                let closing = tokens.closingParen(at: tokens.startIndex)
            {
                let failure = source[opening.range.upperBound ..< tokens[closing].range.lowerBound]
                    .trimmingCharacters(in: .whitespaces)
                failureType = failure
                throwsClause = "throws(\(failure))"
                tokens = tokens[(closing + 1)...]
            }
        }
    }

    struct Parameter {
        let label: String
        let local: String
        let type: String
        let autoclosure: FunctionTypeSyntax?
        let borrowedClosure: FunctionTypeSyntax?

        init?(_ declaration: String) {
            guard let colon = declaration.firstIndex(of: ":") else { return nil }
            let names = declaration[..<colon].split(whereSeparator: \.isWhitespace)
            guard let first = names.first, let last = names.last else { return nil }
            label = String(first)
            local = String(last)
            type = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let function = FunctionTypeSyntax(type)
            let escapes = function?.attributes.contains("@escaping") ?? true
            let isAutoclosure = function?.attributes.contains("@autoclosure") ?? false
            autoclosure = isAutoclosure && !escapes ? function : nil
            borrowedClosure = !isAutoclosure && !escapes ? function : nil
        }
    }
}

extension ArraySlice where Element == SwiftSourceLexer.Token {
    fileprivate func closingParen(at opening: Index) -> Index? {
        var depth = 0
        for index in self[opening...].indices {
            switch self[index].text {
                case "(": depth += 1
                case ")":
                    depth -= 1
                    if depth == 0 { return index }
                default: break
            }
        }
        return nil
    }
}
