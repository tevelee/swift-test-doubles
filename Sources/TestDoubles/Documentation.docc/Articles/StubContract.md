# Stub Contract

Understand how ``Stub`` is constructed, configured, and verified, and where its
runtime support boundary lies.

## Overview

For task-oriented examples built on this contract, see <doc:GettingStarted>.
For construction examples and requirement-order recipes, see
<doc:ConstructionGuide>.

### At a glance

| Shape | Runtime stub path | Notes |
| --- | --- | --- |
| Ordinary protocol methods, getters, setters, subscripts, inheritance, and compositions | Automatic discovery from linked conformers or resilient requirement symbols; explicit requirements otherwise | Compositions use one group per declaring protocol. |
| Effectful getters | Automatic discovery plus complete ``Stub/GetterEffect`` hints, or explicit requirements | Swift metadata omits getter throwing behavior. Concrete typed throws is supported through an explicit `signatureOf:` accessor closure. |
| Swift 6.3 `read` accessors | Configure and verify them like synchronous nonthrowing getters | Stub yields the configured result; Spy forwards the target coroutine when no registration matches; Dummy supports unused dependencies and still rejects invocation. |
| Static requirements, initializers, and dynamic `Self` | Dedicated builders support `Self` results; automatic discovery supports direct and single-`Optional` arguments for bounded instance methods | Use `Stub.withGeneratedValue(_:)` when passing a generated metatype to code under test. |
| Bounded primary associated types | Supported for the documented direct, recursive standard-library container, linked generic-nominal, concrete-reference, setter, initializer, and associated-error slices | See <doc:BoundAssociatedTypes> for exact supported and rejected shapes. |
| Copyable `InlineArray` values | Automatic metadata discovery and ABI transport for canonical nonnegative integer counts | Small integer arrays use general-purpose registers, homogeneous floating-point arrays use floating-point registers, zero-count values use no registers, and large values use indirect storage. |
| Function arguments and results | Automatic for concrete native Swift closures, C function pointers, blocks, and documented structural containers; explicit compiler-typed adapter otherwise | See <doc:FunctionValues>; top-level nonescaping, thin, declaration-level consuming or `inout`, dependent, and parameter-pack closure shapes remain fail-closed. |
| ABI-uncertain imported results | Automatic compiler-proven transport covers methods, indexed getters, forwarding spies, supported function-value results, and tuple leaves returning built-in Foundation values; explicit adapters or generated compiled fallbacks cover custom results | Unproven custom leaves and typed-error buffers remain fail-closed. |
| Unsupported dependent shapes, native Swift-only superclasses, and device-only execution policy | Use ``CompiledStub`` or a hand-written fake | These stay fail-closed instead of guessing at ABI behavior. |

### Construction

``Stub`` supports automatic, flat explicit, and grouped explicit construction.
Automatic construction prefers linked conformer witness thunks. When a
declaring protocol has no linked conformance, it can instead use exact
per-requirement method descriptor symbols emitted for a resilient protocol.
It walks the complete inherited and composed graph, and each declaring
protocol must provide one of those sources.

When automatic discovery is unavailable, prefer ``Stub/Requirement`` factories
using `signatureOf:` protocol members. The compiler then derives the concrete
value types and effects from the declaration. A member reference supplies a
signature, not requirement identity, so entries remain positional.

Source-less factories describe ABI schemas for shapes the
member-reference forms cannot preserve, including dependent values, dynamic
`Self`, initializers, subscripts, and explicit function adapters. Their kind,
order, types, ownership, and effects must match the declaration exactly. If no
runtime source can validate a mismatch, invoking the generated value has
undefined behavior.

Flat ``Stub/Requirement`` values describe one root protocol. Their order is
base-first, depth-first, and first-seen, followed by the requirements declared
on the root. A base inherited through multiple paths appears once. Grouped
``Stub/ProtocolRequirements`` values describe compositions. Each group is keyed
by a bare `Protocol.self`, group order is irrelevant, and requirements inside a
group remain in declaration order. An inherited requirement belongs to its
original declaring protocol; a shared base is grouped once.

Explicit source-less requirement kinds, types, and method effects must exactly
match the declaration. A read-write property or subscript contributes its
getter then setter. Explicit subscript accessors use
`Stub.Requirement.subscriptGetter(indexedBy:returning:)` and
`Stub.Requirement.subscriptSetter(indexedBy:assigning:)`.
An experimental Swift 6.3 `read` property or subscript contributes one
coroutine witness and is described explicitly with the corresponding getter
factory.
Construction validates all reliably discoverable components before allocating
runtime state. Getter throwing behavior remains caller-supplied because witness
symbols do not encode it. Detectable failures are reported as ``StubError``
values.

Direct concrete function arguments and results use automatic discovery across
managed storage, effects, ownership modifiers, nested functions, and supported
actor-isolation metadata. The runtime constructs canonical function metadata
from the witness symbol and pairs compiler-emitted reabstraction thunks already
linked into the client. This does not require protocol source, annotations, or
explicit requirement chunks. The explicit `using:` overloads documented in
<doc:FunctionValues> remain the fallback for the compiler-typed
slice; their `@convention(thin)` adapter repeats the requirement signature and
appends ``Stub/Invocation``.

A direct nonescaping `@autoclosure` is rejected during construction. Its closure
can capture stack storage, while automatic recording and matching retain the
decoded value after the call. Declare that parameter `@escaping`, or use
``CompiledStub`` or a hand-written fake.

The bounded associated-type path uses
``Stub/Requirement/Value/associatedType(named:)`` for a direct dependent value,
``Stub/Requirement/Value/optionalAssociatedType(named:)`` or
``Stub/Requirement/Value/arrayOfAssociatedType(named:)`` or
``Stub/Requirement/Value/setOfAssociatedType(named:)`` for the supported
single-parameter containers. Compose ``Stub/Requirement/Value/optional(wrapping:)``,
``Stub/Requirement/Value/array(of:)``, ``Stub/Requirement/Value/set(of:)``, and
``Stub/Requirement/Value/dictionary(key:value:)``, and
``Stub/Requirement/Value/result(success:failure:)`` for arbitrary recursive
combinations of those containers. Every resolved set element and Dictionary key
must conform to `Hashable`, and every Result failure must conform to `Error`.
``Stub/Requirement/Value/consuming()`` marks any of these dependent method
argument values as consuming. A direct associated typed error is named with
`Stub.Requirement.method(_:returning:throwingAssociatedTypeNamed:isAsync:)`.
``Stub/Requirement/Value/consumingAssociatedType(named:)`` remains a direct-value
convenience. `Stub.Requirement.setter(_:)` describes a dependent setter,
while
`Stub.Requirement.initializer(_:_:isFailable:isThrowing:isAsync:)`
accepts one or more dependent values using the initializer's owned convention.
The stub itself must be specialized as a constrained
existential such as `Stub<any Source<Int>>` so the runtime has concrete metadata
for every binding.

For an unbound existential, ``Stub/AssociatedTypeBinding`` and
``Stub/AssociatedTypeBinding/binding(declaredBy:named:to:)`` inject complete
concrete metadata at construction. This caller-bound mode is limited to
associated types in covariant method and getter results or as a direct typed
error. Swift exposes dependent success results at their upper bound, so fixed
values are checked against the binding when registered and handler results are
checked when invoked. The declaring protocol plus associated-type name forms
the binding identity. Associated inputs remain rejected; use a constrained
existential such as `Stub<any Source<Int>>` for the full dependent interface.

A direct dynamic `Self` result is described by
``Stub/Requirement/Value/dynamicSelf``. Record it with
``Stub/when(returningSelf:)`` and finish with
``StubSelfResultBuilder/thenReturnValue()``, `thenThrow`, or a sync/async `then`
handler. Optional `Self?` uses
``Stub/Requirement/Value/optionalDynamicSelf``,
``Stub/when(returningOptionalSelf:)``, and
``StubOptionalSelfResultBuilder`` to choose a fresh value or `nil`.
TestDoubles creates a fresh payload backed by the same
recorder and runtime resources. The builder validates the recorded return
convention, so an ordinary requirement returning the same protocol existential
continues to use `thenReturn` or `then`. The handler returns `Void` so a payload
associated with another fabricated witness graph cannot be installed
accidentally.

Automatic discovery also accepts direct `Self` and one `Optional<Self>` layer
as arguments to instance methods, synchronous static methods, and synchronous
instance or static subscript getters and setters. Subscript indices support
both opaque indirect `Self` and the direct reference-word layout of a protocol
that declares `AnyObject`. Synchronous throwing subscript getters use automatic
discovery with a `GetterEffect.throwing` hint and preserve successful, untyped
error, and concrete typed-error results. The getter hint supplies the missing
effect bit while its resilient or witness symbol retains the exact typed-error
metadata and dynamic-`Self` index identity. Instance methods support
borrowed/default, consuming, synchronous, async, untyped-throwing, and
supported typed-throwing forms. The declaring protocol determines the ABI: an
ordinary protocol uses opaque indirect storage, while a protocol that itself
requires `AnyObject` uses one direct reference word. A class-constrained child
does not change an inherited unconstrained base requirement's ABI.
Configuration and invocation use generic-opening helper functions because an
existential cannot call a `Self`-taking requirement directly. Explicit
schemas, Spies, superclass-constrained existentials, initializers, async static
methods, `inout`, nested optionals, and other wrappers remain fail-closed.

Playback recording keeps a weak reference to a generated `Self` argument so a
recorder cannot retain its own runtime graph. The original identity is preserved
while that value is alive. If it has been released before verification, capture,
or typed invocation access, the recorder materializes a fresh value from the
receiving Stub's graph; a recorded optional `nil` remains `nil`. Returned
captured and invocation-access values own that graph and remain usable after the
Stub itself is released.

### Configuration and selection

`when` records one protocol invocation using matcher arguments and returns a
builder. Finish every configuration with `thenReturn` for a constant,
`thenThrow` for a fixed error, `then` for typed behavior, or `thenDoNothing` for
a `Void` requirement with no side effect. Ignoring the builder produces a
compiler warning and does not install behavior.

The setter-specific `when` overload records a direct assignment through an
`inout` existential; the assigned value is passed to a typed handler and owned
according to Swift's setter convention. A subscript setter's runtime argument
order is the assigned value followed by its borrowed indices. Matcher recording
preserves source order and aligns it with that witness order before selection
or verification.

Compound assignment and `inout` mutation execute the read-write requirement's
`_modify` coroutine. Configure its ordinary getter and direct setter rather than
capturing a compound expression. The runtime dispatches the getter, yields
metadata-backed writable storage, then dispatches the setter with the final
value. Swift unwind is non-transactional, so a value changed before a thrown
error is written back on the abort path too. Subscript indices are retained
across the yield and passed after the final value in setter ABI order.
The runtime supports legacy direct `_modify` witnesses, the descriptor-based
form emitted for public Swift 6.3 protocols, and Swift 6.4's adjacent legacy
and descriptor compatibility pair.

For a forwarding ``Spy``, a matching getter registration keeps that configured
getter-and-setter path and does not enter the target. An unmatched mutation
enters the target's direct or descriptor-based `_modify` witness, relays its
yielded storage without a copy, retains the target across the access, and
forwards normal resume or abort exactly once. The target therefore owns its
ordinary mutation and writeback semantics.

A Swift 6.3 `read` accessor uses its one coroutine witness as a getter-shaped
recorder dispatch. Configure and verify a property or subscript with the normal
getter APIs. The runtime initializes result storage, yields a borrowed direct or
indirect value, and destroys it only when Swift resumes or aborts the borrow.
This slice is synchronous, nonthrowing, and limited to the borrowed-value ABI.
For a forwarding ``Spy``, a matching registration yields its configured result
without invoking the target. An unmatched call enters the target coroutine,
relays its yielded value and lifetime, and resumes the target exactly once on
both the normal and unwind paths. ``Dummy`` construction remains fail-closed.

Handlers accept arbitrary arity through Swift parameter packs. Async handlers
may suspend as part of the caller's task, preserving task-local values,
cancellation, and priority. An async handler preserves the actor or executor on
which it was formed, including a custom serial executor, and an isolated caller
resumes on its executor. Actor-isolate it or synchronize mutable captures when
the generated existential can be invoked concurrently. Synchronous handlers and
matcher predicates are `@Sendable`.

Static requirements use ``Stub/when(_:fileID:filePath:line:column:)->CallPattern<Result>`` and are
invoked as `type(of: value).requirement(...)`. Initializers are recorded with
the `initializer:` label. Nonfailable initializers complete with
``StubInitializerBuilder/thenInitialize()``, `thenThrow`, or a typed `then`
handler.
Failable initializers choose
``StubFailableInitializerBuilder/thenInitialize()``,
``StubFailableInitializerBuilder/thenReturnNil()``, `thenThrow`, or a typed handler that
returns ``StubFailableInitializerBuilder/Outcome/initialize`` or
``StubFailableInitializerBuilder/Outcome/returnNil``. An initialized value
uses a new private payload that shares the recorder and fabricated witness
tables.

When multiple registrations match, the first registration wins, like the
first matching case of a `switch`. Register specific matchers before broad
fallbacks; an earlier registration shadows any later one it overlaps with.
For a literal-only recording, `Equatable` values use `==`, reference values
(including optional references) use identity, and metatypes use equality. A
value without one of those relations, such as a closure, must use a `Match`
expression. Literals and `Match` expressions may be mixed when each matcher
has a unique argument position. A compiled conformer supplies the position of
a matcher inside `deferredArgument(at:_:)`. The recorder uses placeholder
bytes to locate the remaining matchers among the remaining arguments. If more
than one assignment is possible, recording stops with a rewrite hint. Use
`Match.equal(_:)` or `Match.identical(to:)` for each pinned value to make the
call fully explicit. Variadic and deferred `@autoclosure` arguments retain
their dedicated recording rules.

### Verification

`verify` checks a recorded instance, static, or initializer invocation
immediately and defaults to `1 ... 1`, meaning exactly once. It accepts any
`RangeExpression<Int>`: use `1...`, `...2`, or `2...4` to express lower bounds,
upper bounds, and closed ranges directly. `.exactly(2)` and `.never` are
secondary conveniences for the two cases that ranges spell less clearly. A
``ArgumentCaptor`` in the verification call captures matching arguments for
later assertions. A failed count expectation is reported through
IssueReporting at the caller's file, line, and column, allowing Swift Testing
or XCTest to record a normal issue without terminating the process. Call
counts are never negative, so negative range bounds simply cannot match an
observed call count.

The `verify(_:within:_:)` overload accepts a lower-bounded range such as `2...`
and waits without polling. Calls wake the waiter through the recorder's
generation event; timeout and task cancellation clean up the waiter without
leaving a verification behind. A timeout reports the final observed count at
the caller's source location.

`verifyInOrder` checks that its listed calls form a relative subsequence of the
recorded call log. Every expectation matches a distinct call, while unrelated
calls may occur between matches. It is non-consuming, does not change later
count verification, and records expectations without replaying configured
handlers. Argument captors are transactional across the sequence: they commit
only after every expectation matches. Synchronous and async calls may be mixed
in the async overload. Recorded order follows the post-matcher dispatch
linearization point, where matcher captures, the call log, and a sequenced
behavior reservation are committed atomically. It is not invocation-entry or
handler-completion order.

Every successful immediate, eventual, or ordered verification marks its matched
recorded calls without consuming them. `verifyNoMoreInteractions()` reports the
remaining unverified calls in recorded order. `clearRecordedInvocations()`
clears both the call log and verification ledger while preserving configured
behavior, sequence cursors, and runtime resources.

The labeled `verifyInOrder(mutating:)` overload records mixed method, getter,
and direct-setter sequences through an `inout` value. The label keeps it
unambiguous with the source-compatible nonmutating overload. Use `verify` when
setter count is significant.

Verification reporting is distinct from failures where execution cannot
continue safely. Invoking a value-returning requirement without configured
matching behavior, throwing from a handler attached to a nonthrowing
requirement, or violating the runtime ABI contract remains fatal.

### Matcher recording placeholders

`Match.any()`, `Match.matching(description:where:)`, and ``ArgumentCaptor/capture()``
synthesize valid temporary values while the `when` or `verify` closure records
an invocation. TestDoubles initializes only layouts it can form safely, such as
supported scalar, tuple, enum/optional, metatype, string, array, and recursively
supported struct values.

A reference, existential, function, recursive value, or another unsupported
layout cannot be fabricated as a valid Swift value. Pass a valid value accepted
by the requirement to `Match.any(using:)`,
`Match.matching(using:description:where:)`, or
``ArgumentCaptor/capture(using:)``. That value exists only to make the recorded
protocol call valid; it does not participate in matching and is not captured.

A requirement result may also need a valid value while the `when` or `verify`
closure records its invocation. Use `when(returning:_:)` or
`verify(_:returning:_:)` for reference, existential, optional, and other result
layouts that cannot be synthesized safely. The supplied value is used only
during capture; it does not replace configured behavior. Synchronous and async
forms use task-local context, and an optional `nil` is distinct from not
supplying a recording result.

### Supported protocol shapes

Stub supports instance and static methods, ordinary getters, direct property
setters, protocol subscript getters and setters, and initializer requirements
on ordinary opaque and class-constrained Swift protocol existentials, including
compositions, inherited requirements, and shared diamond bases. Methods may be
synchronous, throwing, async, or async-throwing. Effectful getters require
complete ``Stub/GetterEffect`` hints or explicit requirements; synchronous and
async getters may use a concrete typed error when their explicit
`signatureOf:` closure preserves that error type. Setter values may
use direct, indirect, aggregate, or reference-containing owned values, while
subscript indices are borrowed. Initializers may be nonfailable or
failable and may throw or suspend; their arguments follow Swift's owned
initializer convention. Class existentials
store the generated payload object followed by their root witness tables and
retain the same
resource lifetime as opaque existentials. Each call to the same stub reuses
that payload, while each successful initializer creates a distinct payload.
Direct and optional dynamic `Self` results also create a distinct payload backed
by the same recorder; optional handlers may instead return `nil`. This works for
methods, getters, static requirements, and ordinary untyped throwing or async
effects.

Requirement arguments and results may themselves be ordinary Swift
existentials, including `any Payload`, `any Payload & Sendable`, and
`any Payload & AnyObject`. Automatic discovery reconstructs the same
existential metadata the client uses. When recording one of these arguments,
pass a real conforming value to `Match.any(using:)` rather than trying to
synthesize an existential placeholder. The protocol may be declared at module
scope or nested inside a type namespace.

For an existential metatype argument such as `any Payload.Type`, use a
concrete conformer's metatype: `Match.any(using: SomePayload.self)`. This
lets Swift perform the required conversion while recording the call.

On Apple platforms, an ordinary existential may additionally constrain its
payload to an imported Objective-C class or Swift-defined `NSObject` subclass.
Construction calls the superclass's default initializer, uses that genuine
instance as the existential object, and retains the fabricated runtime graph
through an Objective-C association. Swift protocol requirements, inheritance,
compositions, and concrete-result static requirements use the fabricated
witness tables; concrete superclass members retain their real behavior.
TestDoubles deliberately does not register a process-wide
conformance. Keep the protocol existential: erasing it to `AnyObject` discards
the fabricated witness tables, and dynamically casting it back is unsupported
and may trap under optimization.

A bounded associated-type slice supports one or more concretely bound primary
associated types across the complete layout, including direct protocol
constraints on each type. Declarations may belong to inherited bases, appear
alongside inheritance, or span multiple composed roots. Direct dependent
arguments and results, dependent setters and initializer arguments, and
recursive `Optional`, `Array`, `Set`, `Dictionary`, and `Result` values are
supported. Automatic discovery additionally accepts linked, top-level
generic Swift classes, structs, and enums with one or more type parameters and
supported protocol-conformance key arguments, when every argument recursively
resolves and reconstructed metadata proves the exact nominal descriptor.
Classes retain their fixed reference transport; structs and enums use the
formal opaque, indirect witness-value convention. No source-less explicit
generic-nominal schema is available. An `AnyObject`-constrained
associated type bound to a concrete class uses the documented direct or
single-`Optional` reference slice. Direct
and supported container method arguments may be consuming.
Methods may combine these values with `async`, untyped `throws`, and a direct
associated typed error. Automatic discovery also accepts a typed error whose
outer shape is a proven generic class and whose arguments are direct associated,
concrete, or recursively nested proven generic nominals. Class errors use their
fixed reference transport. Generic struct and enum errors fail closed: their
metadata cannot reveal whether a client uses a direct result or a caller-provided
opaque error buffer. Use a hand-written test double for those protocol
boundaries. Effectful getters must be described explicitly. Both automatic
discovery and explicit
``Stub/Requirement`` construction are supported. See
<doc:BoundAssociatedTypes> for its ABI findings and intentionally narrow limits.
An unbound existential may instead receive a complete set of caller-supplied
bindings when dependent values appear only in covariant method or getter
results. Both automatic discovery and flat explicit construction support this
mode; dependent inputs fail during construction.

Supported value shapes include integer and floating-point values, direct and
indirect aggregates, `Void`, existentials, optionals, enums, tuples, metatypes,
and strings. These source-level types share runtime calling-convention
machinery; they do not each need a dedicated stubbing API. A top-level tuple
that contains a compiler-proven Foundation leaf is decomposed recursively,
including mixed direct and caller-owned indirect result members. A tuple with
an unproven ABI-uncertain leaf remains unsupported because Swift lowers its
elements independently. Optional and nominal wrappers around the same tuple
remain one whole, calibratable value.
Likewise, a `get set` property whose ABI-uncertain value is outside the built-in
Foundation catalog cannot be prepared, even when a test only assigns it: its
required getter still returns the same uncertain type. Model a write-only
boundary as a method, supply a compatible explicit adapter, or use
``CompiledStub`` when the property contract must remain unchanged.
Automatic and linked mangled-type discovery also reconstruct metadata for
other public, top-level generic nominal types whose parameters carry protocol
conformance requirements, not only unconstrained ones. A `struct Box<T:
Codable>` resolves the same way `Array` or `Optional` already do. Ordinary type
parameters have no self-imposed arity limit, and every key protocol requirement
contributes its witness table in descriptor order, including multiple
constraints on one parameter.

On platforms that provide Swift 6.3 `InlineArray`, discovery also accepts its
integer value argument when the generic context identifies that argument as
`.int` and the source spelling is a canonical nonnegative decimal integer.
Copyable element types cross the same runtime boundary as other supported
values: small integer storage uses general-purpose registers, homogeneous
floating-point storage uses floating-point registers, zero-count storage uses
no registers, and larger storage falls back to indirect transport. Metadata
packs, witness packs, non-integer value descriptors, negative, noncanonical, or
overflowing integer spellings, noncopyable `InlineArray` elements, same-type
requirements, base-class requirements, layout requirements, and missing
conformances remain fail-closed.
Instance methods also accept a bounded set of direct, unpadded SIMD
values whose complete lane payload uses one through four 128-bit vector
registers for both arguments and results on arm64 and x86_64. This includes
`SIMD4<Float>` through `SIMD16<Float>` and equivalent full-width vectors over
other scalar types. Automatic and linked mangled-type discovery both resolve
SIMD generic metadata directly (`SIMD2` through `SIMD64`, over any concrete
`SIMDScalar`), the same as any other supported shape; explicit
`.method(signatureOf:)` requirements remain available but are no longer
required just to name a SIMD type. SIMD values still cannot be synthesized as
matcher or result placeholders, so pass them through `Match.any(using:)` and
`when(returning:_:)` when recording needs a placeholder.
Forwarding spies support that same SIMD boundary for ordinary instance methods,
including asynchronous calls, mixed scalar/vector arguments, and all eight
vector argument registers. Synchronous forwarding remains register-only. The
bounded async stack path also accepts complete SIMD spills occupying one
through four registers as described below. Smaller or padded vectors, values
needing more than four vector registers, partial vector spills, nested or
associated-dependent SIMD, accessors, initializers, and static requirements
remain fail-closed.
In particular, `SIMD2<Float>` is intentionally unsupported because Swift 6.3
uses different physical argument shapes on arm64 and x86_64.
Automatically discovered or explicitly described typed-throwing methods support
concrete error types and direct associated error types across otherwise
supported concrete and associated result layouts, including async suspension.
Explicit requirements use `.method(..., throwing:)` for a concrete error or
`.method(..., throwingAssociatedTypeNamed:)` for a direct associated error, and
add `isAsync: true` when needed. Concrete direct values may share result
registers. Associated errors always use caller-provided indirect storage after
substituting their concrete binding, with distinct buffers across an async
continuation. A typed-throwing handler must throw only the declared error type;
TestDoubles
configuration or runtime failures cannot be transported through that restricted
error channel.

Ordinary instance methods may declare copyable, escapable requirement-level
generic parameters, including protocol-constrained parameters, synchronous or
async dispatch, and typed throws. Arguments are recorded through the
caller-supplied metadata, and results may return `T` or one `Optional<T>` layer.
`AnyObject`-constrained parameters use direct reference transport, and
same-type requirements on a generic parameter's associated types preserve the
ordinary metadata transport.
Use `when(returning:_:)` when a result-only generic type has no value from which
capture mode can synthesize a placeholder. Consuming, noncopyable, and
nonescapable generic values remain fail-closed. Forwarding spies support
unconstrained and `AnyObject`-constrained generic parameters across
synchronous, async, and typed-throwing requirements, including `T` and `T?`
results and bounded synchronous metadata spills. Protocol-constrained
forwarding remains fail-closed until its extra conformance-witness words can be
replayed. Base-class constraints, equality between whole generic parameters,
and generic parameter results nested in other containers are not supported.
A method may instead declare one standalone borrowed parameter pack. Its
elements are flattened into recorder order for matching, typed handlers, and
verification; async dispatch copies every element before suspension. The same
standalone shape may forward through a synchronous or async Spy.
Constrained, consuming, multiple, mixed, typed-throwing, and result packs
remain fail-closed.

### Unsupported protocol shapes

- Automatic function values using the thin convention, unresolved associated
  types or parameter packs, top-level nonescaping arguments, declaration-level
  consuming or `inout` closure arguments, differentiable or lifetime-dependent
  metadata, or no matching linked reabstraction thunk or eligible bounded dynamic
  bridge. The dynamic bridge covers ordinary synchronous and async closures,
  including untyped and typed throws, through six direct-to-generic formal
  parameters. Its reverse generic-to-direct layout may use the complete
  general-purpose register bank plus one complete eight-byte general-purpose
  stack word; split, padded, floating-point, vector, dependent, and additional
  spills remain fail-closed. Typed-throwing closure values require macOS 15, iOS
  18, Mac Catalyst 18, tvOS 18, or visionOS 2; isolation, sending,
  ownership-qualified, and parameter-flagged closures require exact linked
  thunks. C function pointers and block values are supported without native
  reabstraction thunks. The
  explicit adapter path supports ordinary async requirements, including typed
  throws, but remains unavailable for initializers, `_modify`, `read`,
  dependent closure shapes, ABI-ambiguous imported value arguments, and
  signatures without a free general-purpose argument register. A
  thick closure cannot serve as that adapter because its abstraction ABI is not
  a witness ABI.
- Associated-type protocols outside the bounded slice documented in
  <doc:BoundAssociatedTypes>, including unbound associated types without
  complete caller bindings, caller-bound dependent inputs, nested dependent
  types outside the supported recursive containers and proven linked generic
  nominal values, broader same-type constraints, reference-associated values
  beyond a direct value or one `Optional` layer, and associated-dependent typed errors
  whose outer shape is optional, another value wrapper, or an unsupported
  generic nominal.
- Superclass-constrained existentials with a native Swift-only base class, a
  bound-associated-type extended layout, no usable `NSObject` default
  initializer, an initializer requirement, or a dynamic `Self` result.
  Objective-C-only protocol existentials are also unsupported.
- `read` accessors in dummies, forwarding Swift 6.4's paired legacy and
  yielding-borrow witnesses through a Spy, and read results containing a
  function or dynamic `Self`. A Stub supports Swift 6.4 `yielding borrow`
  through its `yield_once_2` witness; use a hand-written double for the other
  shapes.
- `Self` arguments outside automatic supported methods and synchronous
  subscript accessors with a direct value or one `Optional` layer. Explicit
  schemas, Spies, superclass constraints, initializers, async static methods,
  `inout`, and wider wrappers remain unsupported.
- Protocols that relax `Copyable` or `Escapable`. Recorder arguments, matchers,
  captors, and results escape into `Any`-backed storage, so move-only or
  lifetime-dependent values need a different recorder model.
- Async getters discovered automatically without ``Stub/GetterEffect`` hints,
  because their throwing behavior cannot be determined safely. Supply complete
  hints or describe effectful getters explicitly.
- Matcher placeholders for references, existentials, and other layouts that
  cannot be initialized safely. Use the corresponding `using:` overload with a
  valid value while recording the invocation.
- Concrete or final methods and devirtualized calls, because only protocol
  witness calls can be intercepted.

The metatype, existential metadata, and raw protocol descriptor expose identity,
layout, requirement count, and requirement flags, but not complete callable
types or effects. A resilient protocol adds exported method descriptor symbols
whose mangled names carry that missing signature. If those symbols are absent
or stripped and no linked witness is available, automatic construction fails
closed. A mismatched caller-supplied signature still violates the ABI contract
even if it cannot be diagnosed during construction.

### Runtime and platform boundary

The package declares macOS 13+, Mac Catalyst 16+, iOS 16+, tvOS 16+, visionOS
1+, and watchOS 9+ deployment targets. CI builds against those minima and
runtime-tests on pinned macOS 26 arm64 and native x86_64 hosts, Linux arm64 and
x86_64 hosts with Swift 6.3+, and the oldest available arm64 simulator runtime
installed with the pinned Xcode. Android arm64 and x86_64 are provisional
cross-build targets.

Android CI cross-builds debug and release test targets with the official Swift
6.3.3 Android SDK and NDK r27d or later. The dependency graph must resolve Echo
0.1.1 or newer for Android ELF image discovery. CI also runs a focused x86_64
emulator demonstration that fabricates, configures, invokes, and verifies a
`Stub`. The full test suites do not currently execute on an Android emulator or
device, so Android remains provisional.

Physical iOS, tvOS, visionOS, and watchOS devices are unsupported because the
runtime generates executable trampoline code and CI cannot exercise device
execution policy. `CompiledStub` remains available when building for those
devices. Linux CI uses the tagged Echo dependency without patching dependency
checkouts. The README installation section lists the complete supported platform
policy.

An async Stub requirement may use the architecture's complete argument-register
banks plus a sequence of complete, independent one- or two-word integer,
`Float16` where available, `Float`, `Double`, or complete SIMD values occupying
one through four 16-byte register fragments. Each SIMD fragment occupies two
consecutive words. Darwin arm64 packs adjacent narrow integers at natural
alignment; non-Darwin arm64 and x86_64 reserve separate eight-byte slots. A
spilled `Float16` or `Float` preserves the platform's ABI storage; a complete
two-word integer occupies two consecutive words. A two-word integer's final
word may contain only its stored bytes plus padding. An independent indirect
argument occupies one pointer word; Stub preparation copies its pointee before
the handler can suspend. The entry
trampoline decodes every spilled value while the caller's invocation frame is
still live, before an async handler can suspend. Arguments are copied into the
retained dispatch state; indirect result and the already proven single
typed-error destination pointer refer to caller-owned async storage and are
retained separately. A split or wider integer value,
partially spilled or more-than-four-register vector value, dependent or
otherwise non-independent indirect argument, accessor, and wider typed-error
stack shape remain fail-closed. Before either an immediate return or a genuine
suspension, the entry bridge removes the compiler-planned, ABI-aligned outgoing
stack reservation exactly once.

A forwarding ``Spy`` supports the corresponding narrow outgoing path for an
async instance method, untyped-throwing or not, with up to eight retained stack
words contributed by complete concrete one- or two-word integer, `Float16`
where available, `Float`, `Double`, or SIMD values occupying one through four
registers. Each SIMD fragment contributes two retained words. Narrow integers
may share a retained word on Darwin arm64; non-Darwin arm64 and x86_64 preserve
their separate eight-byte ABI slots. A two-word
integer must be wholly stack resident and may contain padding after its stored
bytes. The values must spill consecutively. An independent indirect argument
contributes its pointer word, whose caller-owned pointee remains live through
the forwarded call. The target metadata/witness-table pair must follow them on
the same stack path.
Preparation copies every word before the outer entry frame disappears. The
forwarding state then creates Swift 6.3's target witness stack area in
declaration order from those values, target metadata, and witness table,
including x86_64's live implicit slot. The target witness transfers that area
to its continuation boundary exactly once. Indirect results retain the caller's
result storage independently. A typed throw, a ninth retained word, split or
wider integer value, partially spilled or
more-than-four-register vector value, dependent or otherwise non-independent
indirect argument, and async accessor remain fail-closed. Typed closure
adapters keep their independent boundary.

A forwarding ``Spy``'s **synchronous** outgoing path supports up to eight
spilled general-purpose words, sourced from any combination of overflowing
visible arguments and the target's own metadata/witness-table pair. Neither
half of that pair is reserved a fixed register: each independently lands
wherever the target witness's own competitive register allocation puts it —
a register, or a spill to the caller's outgoing stack — exactly matching the
real target function's compiled calling convention, which places its hidden
metadata and witness-table parameters immediately after its visible
arguments, wherever that boundary falls. `td_swift_invoke_witness` copies up
to eight such words as explicit parameters, never through `TDCallFrame`, so
this ceiling is a tested, self-imposed limit rather than an ABI constraint.
Untyped and typed throws compose freely with this, since the swifterror
register is orthogonal to stack transport. A ninth spilled word, split or
padded values, indirect or associated-dependent spilled arguments, vector
spills, and async accessors remain fail-closed. Typed closure adapters keep
their independent boundary.

Automatically discovered function-valued arguments and results may also cross
otherwise supported synchronous, asynchronous, and static forwarding-Spy
method witnesses. Recording borrows and reabstracts a separate closure value
while the original call-frame words continue unchanged to the target,
preserving captured contexts across suspension. Explicit compiler adapters and
function-valued coroutine accessors remain outside that forwarding slice.

### Ownership and concurrency

Configure and verify a stub serially, keep the ``Stub`` itself on one isolation
domain, and do not overlap those operations with calls. Recorder state is
lock-protected for invocation. Configured fixed and sequenced behavior
payloads, matcher and captor state, handler captures, and recorded invocation
arguments are type-erased, so ``Stub`` itself does not conform to `Sendable`.
When `P` conforms to `Sendable`, `stub()` resolves to a `Sendable`-constrained
overload, so the returned existential may cross isolation domains with the
compiler checking that guarantee. When `P` does not conform to `Sendable`,
keep the generated value on the isolation domain that configured it.
``ArgumentCaptor`` is conditionally `Sendable` when its captured value is
`Sendable`.

The generated existential retains its payload, recorder, fabricated witness
table, and page-backed executable veneer arena. Releasing the ``Stub`` does not
invalidate protocol values already produced from it. When the last generated
value releases its payload, TestDoubles unregisters the recorder and unmaps the
arena pages. Construction commits the small conformance-descriptor and
witness-table identity only after the complete existential is created; failed
attempts deallocate those temporary allocations. A committed identity remains
process-stable because Swift's generic-metadata caches may retain it after the
value is gone.

An existential metatype extracted with `type(of:)` does not retain the payload.
Use `Stub.withGeneratedValue(_:)` to keep a generated value alive while passing its
metatype to code under test, and do not let that metatype escape the operation.
Successful initializer results receive their own payload and may outlive both
the source value and the ``Stub``.

See <doc:TrampolineArchitecture> for the implementation behind this contract.
