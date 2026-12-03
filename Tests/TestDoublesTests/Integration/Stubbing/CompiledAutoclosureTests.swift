import Testing
import TestDoubles

private enum LogLevel: Int, Comparable, Sendable {
    case info
    case error

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

private protocol DeferredLogger {
    func log(_ level: LogLevel, _ message: @autoclosure () -> String, file: String, line: Int)
    func trace(_ message: @autoclosure () throws -> String) rethrows
}

private struct DeferredLoggerStubConformer: DeferredLogger, ManualStubConformer {
    let stub: CompiledStub<Self>

    func log(_ level: LogLevel, _ message: @autoclosure () -> String, file: String, line: Int) {
        stub.call(level, stub.deferredArgument(at: 1, message), file, line)
    }

    func trace(_ message: @autoclosure () throws -> String) rethrows {
        stub.call(try stub.deferredArgument(at: 0, message))
    }
}

private struct TraceFailure: Error {}

private struct DeferredComparison: ManualStubConformer {
    let stub: CompiledStub<Self>

    func compare(_ left: @autoclosure () -> Int, _ right: @autoclosure () -> Int, marker: Int, limit: Int) -> Bool {
        stub.call(stub.deferredArgument(at: 0, left), stub.deferredArgument(at: 1, right), marker, limit)
    }
}

/// An `@autoclosure` argument is evaluated after every other argument, so its
/// matcher must be filed under its own position rather than trailing them.
@Suite struct CompiledAutoclosureTests {
    @Test func matchersInsideAnAutoclosureKeepTheirArgumentPosition() {
        let logger = CompiledStub<DeferredLoggerStubConformer>()
        let logs = logger.when {
            $0.log(Match.any(), Match.any(), file: Match.any(), line: Match.any())
        }
        logs.thenDoNothing()

        logger().log(.error, "charge failed: offline", file: "Checkout.swift", line: 89)
        logger().log(.info, "charging 10", file: "Checkout.swift", line: 81)

        logger.verify {
            $0.log(
                Match.equal(.error),
                Match.containsSubstring("offline"),
                file: Match.any(),
                line: Match.any()
            )
        }
        logger.verify(.never) {
            $0.log(
                Match.equal(.info),
                Match.containsSubstring("offline"),
                file: Match.any(),
                line: Match.any()
            )
        }
        let arguments: [(LogLevel, String, String, Int)] = logs.arguments()
        #expect(arguments.map(\.1) == ["charge failed: offline", "charging 10"])
    }

    @Test func mixedLiteralsLocateTheDeferredMatcher() {
        let logger = CompiledStub<DeferredLoggerStubConformer>()
        logger.when {
            $0.log(.error, Match.hasPrefix("charge"), file: "Checkout.swift", line: 89)
        }.thenDoNothing()

        logger().log(.error, "charge failed", file: "Checkout.swift", line: 89)

        logger.verify {
            $0.log(.error, Match.hasPrefix("charge"), file: "Checkout.swift", line: 89)
        }
    }

    @Test func throwingAutoclosuresPropagateFromTheForwarder() throws {
        let logger = CompiledStub<DeferredLoggerStubConformer>()
        logger.when { $0.trace(Match.any()) }.thenDoNothing()

        try logger().trace("ready")
        #expect(throws: TraceFailure.self) {
            try logger().trace(try { throw TraceFailure() }())
        }

        logger.verify { $0.trace(Match.equal("ready")) }
    }

    @Test func knownDeferredPositionWinsWhenItsPlaceholderEqualsALiteral() {
        let stub = CompiledStub<DeferredComparison>()
        stub.when { $0.compare(Match.any(using: 0), 0, marker: 0, limit: 0) }.thenReturn(true)
        stub.when { $0.compare(Match.any(), Match.any(), marker: Match.any(), limit: Match.any()) }.thenReturn(false)

        #expect(stub().compare(7, 0, marker: 0, limit: 0))
        #expect(stub().compare(7, 0, marker: 1, limit: 0) == false)
        stub.verify { $0.compare(Match.any(using: 0), 0, marker: 0, limit: 0) }
    }

    @Test func eagerMatcherIsInferredInTheSlotsLeftByDeferredMatchers() {
        let stub = CompiledStub<DeferredComparison>()
        stub.when {
            $0.compare(Match.greaterThan(0), Match.lessThan(0), marker: Match.equal(0), limit: 9)
        }.thenReturn(true)
        stub.when { $0.compare(Match.any(), Match.any(), marker: Match.any(), limit: Match.any()) }.thenReturn(false)

        #expect(stub().compare(3, -5, marker: 0, limit: 9))
        #expect(stub().compare(-5, 3, marker: 0, limit: 9) == false)
        #expect(stub().compare(3, -5, marker: 1, limit: 9) == false)
    }

    @Test func aPrecomputedMatcherCanBeForwardedThroughAnAutoclosure() {
        let stub = CompiledStub<DeferredComparison>()
        stub.when {
            let value = Match.any(using: 7)
            return $0.compare(value, 0, marker: 0, limit: 9)
        }.thenReturn(true)

        #expect(stub().compare(42, 0, marker: 0, limit: 9))
    }
}

#if compiler(>=6.2) && (os(macOS) || os(Linux) || targetEnvironment(macCatalyst))
    @Suite struct CompiledAutoclosureExitTests {
        @Test func ambiguousPrecomputedMatcherStillFailsAfterDeferredPlacement() async throws {
            let result = try await #require(
                processExitsWith: .failure,
                observing: [\.standardErrorContent]
            ) {
                let stub = CompiledStub<DeferredComparison>()
                _ = stub.when {
                    let value = Match.any(using: 0)
                    return $0.compare(value, Match.lessThan(0), marker: 0, limit: 9)
                }
            }
            let diagnostic = try requireStandardErrorDiagnostic(from: result)
            #expect(diagnostic.contains("positions could not be determined safely"))
        }
    }
#endif
