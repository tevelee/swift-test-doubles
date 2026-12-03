import Testing
@testable import TestDoubles

// Class-typed values cannot be synthesized as recording placeholders, so
// each test exercises the registry with its own class to stay independent
// of parallel tests sharing the process-global registry.
final class PlaceholderArgumentUser: @unchecked Sendable {
    let name: String
    init(name: String) { self.name = name }
}

final class PlaceholderResultUser: @unchecked Sendable {
    let name: String
    init(name: String) { self.name = name }
}

final class PlaceholderPrecedenceUser: @unchecked Sendable {
    let name: String
    init(name: String) { self.name = name }
}

// Internal, not private: the conformers double as automatic-discovery
// fixtures, whose conformance records must stay reachable in release builds.
protocol PlaceholderRegistryDirectory {
    func displayName(for user: PlaceholderArgumentUser) -> String
    func currentUser() -> PlaceholderResultUser
    func badge(for user: PlaceholderPrecedenceUser) -> String
}

struct RealPlaceholderRegistryDirectory: PlaceholderRegistryDirectory {
    func displayName(for user: PlaceholderArgumentUser) -> String { user.name }
    func currentUser() -> PlaceholderResultUser { PlaceholderResultUser(name: "real") }
    func badge(for user: PlaceholderPrecedenceUser) -> String { user.name }
}

private struct PlaceholderResultSource: ManualStubConformer {
    let stub: CompiledStub<Self>

    func number() -> Int { stub.call() }
}

final class AggregatePlaceholderToken: Sendable {}

// Keep the runtime fixture and its conformance visible across test files so
// optimized builds preserve the witness entries used for discovery.
protocol PlaceholderValueSource {
    func number() -> Int
    func sample() -> (Double, AggregatePlaceholderToken)
    func echo<Value>(_ value: Value) -> Value
}

struct LivePlaceholderValueSource: PlaceholderValueSource {
    func number() -> Int { 0 }
    func sample() -> (Double, AggregatePlaceholderToken) { (0, AggregatePlaceholderToken()) }
    func echo<Value>(_ value: Value) -> Value { value }
}

@Suite struct PlaceholderRegistryTests {
    @Test func runtimeAndCompiledResultsHonorTheSameFactoryAndExplicitPrecedence() throws {
        let runtime = try Stub<any PlaceholderValueSource>(discoveringFrom: LivePlaceholderValueSource())
        let compiled = CompiledStub<PlaceholderResultSource>()
        let calls = LockedCounter()

        Match.Placeholders.withFactory({
            calls.increment()
            return 47
        }) {
            runtime.when { source in
                let value = source.number()
                #expect(value == 47)
                return value
            }.thenReturn(123)
            compiled.when { source in
                let value = source.number()
                #expect(value == 47)
                return value
            }.thenReturn(123)
            #expect(runtime().number() == 123)
            #expect(compiled().number() == 123)

            runtime.verify(returning: 91) { source in
                let value = source.number()
                #expect(value == 91)
                return value
            }
            compiled.verify(returning: 91) { source in
                let value = source.number()
                #expect(value == 91)
                return value
            }
            #expect(calls.value == 2)
        }
    }

    @Test func aggregateRecordingUsesOneLeafFactoryPerValue() throws {
        let runtime = try Stub<any PlaceholderValueSource>(discoveringFrom: LivePlaceholderValueSource())
        let global = AggregatePlaceholderToken()
        let scoped = AggregatePlaceholderToken()
        let calls = LockedCounter()
        Match.Placeholders.register { global }
        defer { Match.Placeholders.unregister(AggregatePlaceholderToken.self) }

        _ = Match.Placeholders.withFactory({
            calls.increment()
            return scoped
        }) {
            Match.Placeholders.withFactory({ 47.0 }) {
                runtime.when { source in
                    let value = source.sample()
                    #expect(value.0 == 47)
                    #expect(value.1 === scoped)
                    return value
                }.thenReturn((1, global))
            }
        }
        #expect(calls.value == 1)
        #expect(runtime().sample().1 === global)
        runtime.verify { source in
            let value = source.sample()
            #expect(value.1 === global)
            return value
        }
    }

    @Test func genericRecordingChoosesAFactoryBeforeReusingTheArgument() throws {
        let runtime = try Stub<any PlaceholderValueSource>(discoveringFrom: LivePlaceholderValueSource())
        _ = Match.Placeholders.withFactory({ 47 }) {
            runtime.when { source in
                let value = source.echo(3)
                #expect(value == 47)
                return value
            }.thenReturn(123)
        }
        #expect(runtime().echo(3) == 123)
        runtime.verify { source in
            let value = source.echo(3)
            #expect(value == 3)
            return value
        }
    }

    @Test func registeredFactorySuppliesArgumentRecordingValues() throws {
        Match.Placeholders.register { PlaceholderArgumentUser(name: "recording") }
        defer { Match.Placeholders.unregister(PlaceholderArgumentUser.self) }

        let stub = try Stub<any PlaceholderRegistryDirectory>()
        // Without the registration, Match.any() would halt: a class placeholder
        // cannot be synthesized and would need Match.any(using:).
        stub.when { $0.displayName(for: Match.any()) }.thenReturn("stubbed")

        let directory: any PlaceholderRegistryDirectory = stub()
        #expect(directory.displayName(for: PlaceholderArgumentUser(name: "eve")) == "stubbed")
    }

    @Test func registeredFactorySuppliesReturnRecordingValues() throws {
        Match.Placeholders.register { PlaceholderResultUser(name: "recording") }
        defer { Match.Placeholders.unregister(PlaceholderResultUser.self) }

        let stub = try Stub<any PlaceholderRegistryDirectory>()
        let configured = PlaceholderResultUser(name: "configured")
        // Without the registration, recording currentUser() would halt and
        // need the returning: overload.
        stub.when { $0.currentUser() }.thenReturn(configured)

        let directory: any PlaceholderRegistryDirectory = stub()
        #expect(directory.currentUser() === configured)
    }

    @Test func explicitUsingValueWinsOverTheRegisteredFactory() throws {
        let counter = LockedCounter()
        Match.Placeholders.register {
            counter.increment()
            return PlaceholderPrecedenceUser(name: "registered")
        }
        defer { Match.Placeholders.unregister(PlaceholderPrecedenceUser.self) }

        let stub = try Stub<any PlaceholderRegistryDirectory>()
        stub.when { $0.badge(for: Match.any(using: PlaceholderPrecedenceUser(name: "explicit"))) }
            .thenReturn("stubbed")

        let directory: any PlaceholderRegistryDirectory = stub()
        #expect(directory.badge(for: PlaceholderPrecedenceUser(name: "eve")) == "stubbed")
        #expect(counter.value == 0)
    }
}
