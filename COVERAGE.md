# API coverage and native parity

This document says what `SwiftAttributeGraph` implements, how closely each part behaves like Apple's `AttributeGraph.framework`, and what is
still open or was never measured. It is a status report, not a promise: where parity was not measured it says so.

- **Reference:** the `AttributeGraph.framework` that ships with **macOS 15.8.3** (build 24H241, Apple Silicon). It is the only reference used for
  measurements. APIs that exist only in a newer SDK are out of scope (see [Out of scope](#out-of-scope)).
- **Last verified:** 2026-11-27 para la campaña histórica; actualización de contadores y contextos del 2026-11-28 al final. macOS arm64.

## How parity is established

The engine is written from scratch. Its behaviour is compared with the native framework by a **differential oracle**: a small probe program is
compiled twice, once against Apple's framework and once against this package, and the same scenario runs on both sides. Each scenario prints one
line per observation, and the lines are compared. Scenarios are run in debug and release, three times each, in separate processes (a native
abort is not a finding until the probe itself is ruled out as its cause).

Every row below carries one of these evidence levels:

| Level | Meaning |
|---|---|
| **O** | *Oracle-identical.* The same scenario ran on the native framework and on the engine, with identical output. |
| **M** | *Measured natively, verified by unit tests.* The behaviour was measured on the native framework, and the engine's unit tests encode the measured values. The probe could not run the scenario on the engine's side because it uses Apple-only API spellings the engine does not have (for example `Subgraph.apply` or `Attribute(body:value:flags:update:)`). A test written by hand can fix a wrongly copied value, so **M is weaker than O**. |
| **S** | *Specified, not measured.* Implemented from the public headers and the Swift interface, covered by unit tests, never compared with the native framework. |

## Summary

| Measure | Result |
|---|---|
| Oracle scenarios (211) | **All 211 identical**; stable over 3 repeats, debug and release |
| Differential fuzzer of the whole graph (subgraphs, attributes, rules, flags, invalidations, deferrals; 2 contexts) | **Flags off: 0 differences in 140,000 sequences of 40 operations** (debug and release, two ranges); at 80 operations 2 in 10,000 (seeds 4863 and 6786, difference 12). **Extension phases** (5,000 seeds from 0 and from 200000, 40 operations): indirect and offset attributes 0 and 0, cancellation 0 and 0, resumable rules 0 and 0, values other than integers 0 in a continuous run (1 to 4 in the cold window at the start of a process, difference 14), cached values 6 and 5, all phases together 4 and 0. Confirmed by a second run on commit `fc39a9e` (engine of `d36b009`); cached values and the all-phases run only have the differences listed in *Not measured or pending* |
| Engine unit tests | 883 pruebas en debug y 882 en release sin paralelismo; incluidas profundidad y rendimiento. Ver actualización del 2026-11-28 al final |
| Public declarations of the native Swift interface | **Compile audit** (automated since 2026-11-28 by `tools/Scripts/audit_api.py` of the SDK, which writes `docs/AttributeGraph/AUDITORIA-API-CONTRA-INTERFACE.md`): 177 of 188 function and property references resolve against the engine (176 plainly, and `Attribute.validate`, which the script reports as a signature mismatch and which comes from how it assigns the native declaration to a type). The other 11 are out of scope (see [Out of scope](#out-of-scope)) |

How the API count was made: a Swift file with one reference per function and property of the native Swift interface (with its argument labels) is
compiled against the engine. An error saying the member does not exist is a gap; any other error (a generic parameter that cannot be inferred, an
instance member used on its type) means the name resolves. Counting names in the sources does not work for `init`, `subscript` and common names such
as `description`, and an earlier version of this page used it and claimed 251 of 252; that figure was wrong. Initializers and subscripts are not covered by this compile audit: initializers were checked one by one when the creation API was added (not re-run since), and the `cov79-a-*` oracle scenarios cover the subscripts. A reference that resolves says nothing
about behaviour: the evidence levels below are the statement about behaviour.

## Fuzzer notes

The full-graph fuzzer (`GraphFuzzer.swift` of the probe, run by Gemini and audited here) generates deterministic sequences from a seed, runs them on native and on the engine, and compares the whole trace; an abort counts as the same result when it happens in the same operation. It keeps away from the behaviours accepted as differences (reading an attribute of an invalidated subgraph, writing an attribute that was given an input). Behind their own flags it also generates indirect and offset attributes, values other than integers, resumable rules, cancellation and cached values. It does not generate shared contexts, observers or reflection yet. The indirect phase showed two rules: native `AGGraphSetValue` stops with `non-direct attribute id` when the identifier is an indirect one (so `IndirectAttribute.value = ...` stops the program, where the engine used to write the source), and `indirect_attribute_set` never looks at the old source, so an indirect whose source died can be redirected (about 1,600 differing sequences per 5,000 before, none in 8,000 now). The cancellation phase showed what native does with the node of a cancelled rule (decompiled `UpdateStack::update` of 15.8.3 and the fuzzer): it keeps the value the rule returned, leaves the node dirty, clears its pending bit and keeps the `changed` bit of its input edges, so the rule runs again on the next read only if an input edge is still marked; a rule that read nothing before cancelling, or whose inputs had not changed, is not run again, a cancelled frame that is popped without running keeps its bits (`valueState` 89, not 91), the value a cancelled rule returned is stored and moves its version so a reader sees it, and `Subgraph.update` updates a node once per call; 34 of the 36 lines of `ver39` (cancellation with 0 to 3 inputs, with and without a parent, of the outer frame, inside `Subgraph.update`, and the indirect chains and value states) were reproduced on both sides and are identical, the other two being the `setSource` to a freed attribute (both stop) and the observed source write, not run on the engine (3,814 and 3,773 differing sequences per 5,000 before, none in 8,000 now). Seeds 2366 and 2631 of the cached-value phase showed that native names an attribute by its offset, with no generation: a handle to a freed attribute equals the one that takes its slot, so a cached rule keyed by an attribute is found again with the new one. `Attribute` and `AnyAttribute` now compare the slot and the graph, not the generation (`ReusedAttributeIdentityTests`). Seeds 1995, 24432 and 62457 were isolated and fixed (an input read from outside a rule is not updated through its `addInput` edges). One kind still differs: the `forEach` order of seeds 4863, 37437 and 172746 (difference 12), and nothing else is known to differ after the last fix (seeds 76354 and 127117, see the row on pending invalidations).

## Parity by area

| Area | Implemented | Evidence | Notes |
|---|---|---|---|
| **Subgraph lifetime, hierarchy and invalidation order** (create, link, unlink, release of the last handle, shared children, children in other contexts, tags, parents, observers) | Yes | **O** | Hundreds of observations in the scenarios plus the fuzzer. Releasing the last handle invalidates the subgraph, as natively. Invalidations a rule asks for are delivered where native delivers them: not when the read ends, but in the next explicit update, invalidation, `forEach`, end of a deferral or invalidation of a context, most recent request first. |
| **Graph contexts** (shared contexts, context ids, update and invalidation callbacks, needs-update state) | Yes | **O** | |
| **Reads, writes, dirty and pending state, version cuts, prefetch, transactions, deadline, cooperative cancellation, diamonds** | Yes | **O** | |
| **Cold dependency chains** (first evaluation of a deep chain) | Yes | **O**, plus engine depth tests | The engine adds a stack-budget guard and resumable rules, which have no native counterpart (see [Engine-only features](#engine-only-features)). |
| **Indirect, offset, weak, optional and erased attributes** | Yes | **O** | Includes `unsafeCast(to:)`, dynamic member lookup on `WeakAttribute` and `OptionalAttribute`, and the casts of `AnyOptionalAttribute` and `AnyWeakAttribute`. |
| **Comparison** (`compareValues`, `ComparisonMode`, `ComparisonOptions`) | Yes | **O** | The cold path of the native comparison (first call, layouts built asynchronously, compares bytes) is deliberately not reproduced. `ver31` (macOS 15.8.3) shows it for `Attribute(value:)`: in a short process a write is compared by its bytes (`0.0` to `-0.0` changes, an always-true `==` with other bytes changes), and once the layout is ready (one debug run flipped, and the fuzzer in a long process) it uses `==`, as the engine does. Changing the engine to bytes was tried and reverted: the `FUZZ_VALUES` fuzzer went from 1 difference in 5,000 sequences to about 100. |
| **`Rule`, `StatefulRule`, `RuleContext`, `AnyRuleContext`, `Map`, `Focus`, `External`, `ObservedAttribute`, `_AttributeBody`** | Yes | **O** and **M** | Stateful reads, `changedValue`, `valueAndFlags`, `RuleContext(attribute:)`. `RuleContext.hasChanged` is covered by unit tests only (level **S**). The body defaults are **M** (see the next row). |
| **`AttributeTypeFlags` and the defaults of `flags`, `comparisonMode`, `_hasDestroySelf`** | Yes | **M** | Bits follow the native header. A plain body, a rule and a stateful rule default to flags `mainThread` and mode `equatableUnlessPOD`; `External` to no flags and `equatableAlways`; `Map` and `Focus` to no flags. Nothing in the engine reads these values. |
| **`Rule.cachedValue`, `cachedValueIfExists`, `_cachedValue`** | Yes | **M** | Key is the rule type plus `==`; one cache per subgraph; the `owner` picks the subgraph; changed inputs re-evaluate. Aging matches native: an entry is parked with age 1, each *pass* (an invalidation, `update(_:flags:)` or the end of a deferral of invalidations) adds 1, it is freed at 255, and a new key takes over the oldest parked entry of age 2 or more. |
| **`Graph.withMainThreadHandler`, `mainUpdates`** | Yes | **M** | A dirty rule read from the top goes through the handler once; the handler is off while its closure runs; a clean rule never calls it. Handlers nest. |
| **`Graph.outputValue`, `setOutputValue`** | Yes | **M** | Nil before the first write, previous value on a later run, last write wins, equal values cut propagation, a rule's `return` replaces what was written. |
| **`AnyAttribute.valueType`, `_bodyType`, `_bodyPointer`, `indirectDependency`** | Yes | **M** | Indirect and offset attributes stop the program where native does. |
| **`Attribute.unsafeOffset(at:as:)`, `AnyAttribute.unsafeOffset(at:)`** | Yes | **M** | The erased variant makes a typeless attribute and materialises the typed one when it is cast, once per type. |
| **Tuples** (`TupleType`, `UnsafeTuple`, `UnsafeMutableTuple`, `withUnsafeTuple`) | Yes | **O** | Real Swift layout (alignment per element, no trailing padding); destruction releases the elements. |
| **`Metadata.forEachField`, `withUnsafePointerToEnumCase`** | Yes | **O** for structs | See [Not measured](#not-measured-or-pending) for classes and enums. |
| **Creation API** (`Attribute(value:)`, `Attribute(type:)`, `Attribute(_:)` for `Rule` and `StatefulRule`, `Attribute(identifier:)`, `WeakAttribute(base:)`) | Yes | **M** | Takes the graph from the current subgraph and stops the program without one, as native does (`attempting to create attribute with no subgraph`). |
| **`Rule` and `StatefulRule` members** (`attribute`, `context`, `initialValue`, and for stateful rules `value`, `hasValue`, `updateValue()`), **`Subgraph.forEach`**, **`mutateBody` and `addInput(_:options:token:)` on `Attribute` and `AnyAttribute`**, `AnyAttribute.current`, `description` of `AnyAttribute` and `AnyWeakAttribute`, `OptionalAttribute.changedValue(options:)` | Yes | **O** | Round `api17` and its follow-up: the same scenarios ran on both sides with identical output, except the `valueState` raw numbers, which `ver33` later measured and the engine now reports as native does (a rule carries 0x10 and 0x40 next to the documented bits, and one that has not run is dirty and pending: 83, 88, 89; an input made with no value stays at 11). `StatefulRule.initialValue` is not visible inside `updateValue()`, as natively (`hasValue` is false on the first run and reading `value` stops the program), and `mutateBody(as: External<Value>.self)` runs on a value attribute. After these three differences were found the engine was changed and covered by unit tests; those scenarios were not re-run on both sides (**M**). `addInput` options and token showed no effect on the number of evaluations; the order of the inputs was not measured. |
| **`Subgraph.intersects(flags:)` and the cut of `forEach`** | Yes | **O** | Native reads a summary of flags per subgraph that only grows: it includes the descendants, it is not reduced by clearing a flag, unlinking a child or the death of a child, and a child that waits to be invalidated still answers `true` while one that was invalidated answers `false` (its parents keep the bit). `forEach` leaves at once when the summary does not intersect and otherwise delivers the pending invalidations at its end even if it visits nothing. Measured in `ver6c` to `ver9g`, implemented, and re-run on both sides in `ver6c` to `ver10f` (30 scenarios, debug and release, 3 repeats, identical). `Subgraph.update(flags:)` does not reduce the summary. A shared child unlinked from one parent leaves that parent's summary. A subgraph invalidated for real answers `false` and visits nothing. |
| **Pending invalidations and `isValid`** | Yes | **M** | Found by the full-graph fuzzer. While an invalidation waits (inside a rule, a `forEach` callback, `withoutSubgraphInvalidation` or `withMainThreadHandler`), only the requested subgraph reads as invalid; its children stay valid until delivery (`ver14b1a` to `ver14b1d`). Dropping the handle of a pending subgraph delivers nothing; dropping the handle of one of its children delivers the pending request (`ver14b2`). Implemented from those measurements, not re-run on both sides. |
| **Writing an attribute that has an input** | Yes | **M** | Native stops in `value_set` when a value attribute was given an input with `addInput` and is then written (`ver14b3b`); the engine now stops too. Adding the input alone, and writing the source of a rule, are fine in both (`ver14b3a` to `ver14b3d`). |
| **`Subgraph.forEach` and the order of visit** | Yes | **M** | Measured in `ver15a` and `ver15b`: a flag mask matches when it shares at least one bit with the attribute's flags, in `intersects`, `forEach` and `update` alike (same on both sides). Native visits the attributes of a subgraph in the reverse of the order their flags were set (not of their creation); the engine now does. Native keeps the nodes of a subgraph in pages of 512 bytes (24 of header) and visits the newest page first, then each page in the reverse of the order the flags were set. A node takes 28 bytes plus its body (aligned to the body; a body larger than 128 bytes, or one that is not bitwise takable such as a struct with a `weak` reference, is kept apart and the node holds a pointer of 8), which gives 17 nodes per page with no body, 12 with a body of 8, 10 with 16, 7 with 32 and 3 with 128 (`ver25`, 40 sizes measured, all consistent). The switch to the pointer is exactly at 129 bytes. An input is its node (28 bytes) followed by its value, allocated apart and aligned to the value, so the node can fit in a page when the value does not (inputs of 24 and 32 bytes aligned to 8 and of 64 bytes aligned to 1 fit one more than a size-only count says). The engine places each node in the same way, and the value of a rule when it first runs. The pages come from one table per graph, in which a subgraph takes a page when its next allocation does not fit in the one it is filling and gives all of them back when it is freed, the lowest free page first (`ver35`, `ver36`); a node's identifier is its page times 512 plus its position (the first node of a graph is 536), the slot of a freed node is given only to the next node that lands at the same identifier, and `Attribute` and `AnyAttribute` compare by that slot, not by generation, as native does (`NativeOffsetTests`, `ReusedAttributeIdentityTests`). What a page leaves at its end (4 to 16 bytes) is a free block that a later request of the same size class takes, so the 8-byte value of the 13th `Int` input goes to the end of the first page (`ver37`); and the observers of a subgraph take 24 bytes of its first page. Native shares the page table among every graph of the process and the engine keeps one per graph, so what another graph does cannot move an identifier; `ver25` (129 cases) and matrix C (135 cells) agree with native. Setting the flags of an attribute that already has some, or changing them, keeps its place; clearing them and setting them again moves it to the front (`ver16a`, same on both sides). `forEach` does not go down into a child that lives in another context, nor into what is below it, although `intersects` counts it (`ver16`, seed 5022, and the decompiled `Subgraph::apply` of 15.8.3, which pushes the children only of the subgraphs it processes). |
| **`Subgraph.update(flags:)` delivery** | Yes | **M** | Native delivers the pending invalidations after each subgraph the walk processes, not only at the end (decompiled `Subgraph::update` of 15.8.3; fuzzer seed 4083). Implemented; the update walk of the engine is still not the stack walk of native, and the context rule of `forEach` was not checked for `update`. |
| **`addInput` on inputs and on existing edges** | Yes | **M** | Found by the full-graph fuzzer (seeds 1419, 19905, 1995, 24432, 62457). An input that was given an edge is not brought up to date when it is read from outside a rule (its sources are not evaluated), so writing it afterwards stops the program (`ver14b3b`, `ver19a3`); read from inside a rule it is brought up to date and its edges are dropped (`ver19a4`, `ver19a12`, seed 12182). Adding an edge that already exists moves nothing, so the rule still runs again after its input changed. Implemented from the fuzzer traces and the matrix `ver19a`; `ver20a`, `ver20b` not re-run on both sides. |
| **Pending invalidation and the inputs of a rule** | Yes | **M** | Native does not bring up to date an input whose subgraph waits to be invalidated when it checks the inputs of a rule: it counts it as changed and runs the rule (decompiled `UpdateStack::update` of 15.8.3; fuzzer seeds 76354 and 127117 matched with it). The first version skipped every such input and broke 11 sequences that gave the right value before (seed 1258: the value was stale); it now skips only an input that has no value yet, which fixes both families on the seeds compared with the previous engine. No isolated scenario tells the two cases apart yet. |
| **Writing a rule or an input** | Yes | **M** | Native `value_set` stops (`can only set initial value of computed attributes`) only when the attribute has at least one input edge and already has a value (decompiled 15.8.3; matrix A of the oracle, 16 cells). So an input that was given an edge cannot be written, a rule that has not run can be given a value and still runs on its next read (its result replaces the value), and a rule that read something cannot be written. The engine used to stop on every write to a rule. Not re-run on both sides. |
| **`addInput` on a dirty rule** | Yes | **M** | Native flags the edge as changed when the node is dirty at that moment (decompiled `Graph::add_input`: the edge takes the dirty bit of the node), also when the source is already an input. A stateful rule then sees it as changed through `changedValue` (`ver24a` to `ver24c`, fuzzer seeds 202062, 208568, 220406). Implemented; the three seeds give the native value in the engine; not re-run on both sides. Repeated edges give no observable difference (`ver24-rep`, 16 cells). |
| **`Subgraph.apply(_:)`** | Yes | **M** | Makes the subgraph current and delivers no pending invalidation when it ends (`fup-c`). Invalidations asked for inside a rule wait for the next `forEach`, update or invalidation. |
| **`Attribute.value` read outside a rule** | Yes | **O** | Evaluates, caches and records no dependency. Two scenarios abort natively and differ (see below). |
| **`visitBody`, `mutateBody`, `breadthFirstSearch`** | Yes | **O** | |
| **Documentation** | Yes | n/a | Every public declaration (519 at the time of writing) has a `///` comment. |

## Known differences from the native framework

These are behaviours where the engine is known to differ. They are intentional unless marked *open*.

| # | Difference | Status |
|---|---|---|
| 1 | **Creating an attribute with no current subgraph** aborts natively (`attempting to create attribute with no subgraph`). The Apple spellings (`Attribute(value:)` and the others) abort too, but the graph-level methods (`Graph.makeInput` and similar) still create the attribute. | *Open* for the graph-level methods. |
| 2 | **Reading an attribute whose subgraph was invalidated, outside a rule,** crashes natively (a segmentation fault, effectively undefined behaviour). The engine stops with a message. | Intentional. |
| 3 | **`Graph.outputValue` and `setOutputValue` outside an update** crash natively with no message. The engine stops with `no attribute updating`. | Intentional. |
| 4 | **`cachedValueIfExists` on a subgraph that never cached a rule of that type** crashes natively (the native code calls a missing closure). The engine returns `nil`. | Intentional. |
| 5 | **A handler for `withMainThreadHandler` that runs its closure twice** crashes natively. The engine does not guard against it. A handler that never runs it stops the program in both. | Intentional. |
| 6 | **Recycling a cache entry** reuses the node natively; the engine frees it and makes a fresh one. Values and the number of evaluations agree; only the attribute identity differs. | Intentional, observable only through identifiers. |
| 8 | **`Rule.attribute`, `Rule.context`, `StatefulRule.attribute` and `StatefulRule.context` read outside a rule** return a meaningless identifier natively (`#4235821056` in the runs, no abort). The engine stops with a message. | Intentional. |
| 7 | **Casting an erased offset attribute** returns another identifier than the erased attribute. Natively the identifier was not compared. | Not measured. |
| 9 | **Reading, from a live rule, an attribute whose subgraph was invalidated** stops the program in the engine. Native stops, crashes (`SIGBUS`, `SIGSEGV`) or reports a false cycle in nine scenarios built for it (`ver17a0` to `ver17a9`), and returns `0` only for a rule with no inputs; the fuzzer found sequences where it returns `0` or the previous value. What it does depends on what is left in the freed slot: undefined behaviour. | Intentional. |
| 10 | **Order of the notices when pending invalidations and handle drops mix in a tree with shared children** (`ver15c2` to `ver15c5`, `ver16c1` to `ver16c4`). Cause found for the diamond (`ver16c2`): the engine rearranged the children at the moment of the request, and native only does it when it delivers it (`invalidate_and_delete_` and `invalidate_now` of 15.8.3). Fixed and covered by a unit test; the other three cases have not been re-run on both sides. | *Open* until re-run. |
| 11 | **Writing an attribute that was given an input with `addInput`**: native stops with `can only set initial value of computed attributes`, except in two sequences (`ver19a4`, `ver19a12`: the source changed and the attribute was read from inside another rule before). The engine stops in all of them. The condition natively depends on internal node fields not decoded; the case is rare (nothing writes an attribute it gave an input). `ver19a8` (the source is a rule that never ran, then `mutateBody`, a read from a rule and the write) still differs: native stops, the engine writes. | Accepted. |
| 12 | **Order of `forEach` after rules ran (fuzzer seeds 4863, 37437, 172746)**: the page of a node also depends on what native allocated in the same page before: the input and output edges of the rules that ran (`ver26-page-edges`: 1 to 8 edges move the capacity by one or two nodes, in ways not modelled yet). The engine counts the nodes and the values, not the edges. Only the order of visit changes (`PERSISTE-SIN-RESULTADOS`, or `ABSORBIDA` for seed 37437). `ver27` shows it is not a size table: with one rule and `k` of 1 to 8 inputs the capacity stays at 10 and drops to 9 at `k` = 9, but with six rules it goes 3 (`k` 1 and 2), 13 (`k` 3 and 4), 11 (`k` 8) and 3 (`k` 9 to 16), which points to edge blocks that are allocated, freed and reused by size. Seeds 4863 and 172746 differ in two `forEach` lines each, 37437 in one. A page simulator fitted to 984 native measurements reaches 75 % and does not close the rule (see `docs/AttributeGraph/AJUSTE-ESPACIO-ARISTAS.md` in the SDK). | Accepted. |
| 13 | **The page table is per graph.** Native keeps one table of pages for every graph of the process, so a graph can take a page that another one freed; the engine keeps one per graph, so what another graph does cannot move an identifier. Equality of two handles of different graphs differs only in a case that is not reachable (handles carry the tag of their graph). | Accepted. |
| 14 | **Comparison of what is written to an input is by bytes while the layout of the type is cold, and by `==` once it is ready** (native, `ver31`, `ver32`: cold and warm give different results, and the layout is built in the background, so it depends on time). The engine always compares as the warm native does, and the fuzzer sees the cold window only at the start of a process (seeds 500, 501, 4523, 4546, 4547, 200014, 203506). Trying always-bytes made the phase 100 times worse and was reverted. | Accepted. |
| 15 | **`valueState` of an input that was given an edge with `addInput`** and then became dirty is 25 natively (9 in the engine), and a `mutateBody` with invalidation over a source that was already dirty does not dirty its reader natively (8, against 9); a rule that reads two inputs, one of which dies during its own update, is 89 natively (88). Seeds 1740, 4057, 4787, 3362, 201456, 203523. | Open. |
| 16 | **Cached entries that native has already evicted** are still found by the engine (`cachedValueIfExists` returns a value where native returns `nil`; seeds 893, 1164, 2675, 202580, 204017), and the evaluation counter of one sequence (202210) differs. | Open. |
| 17 | **A subgraph made through a shared graph handle** (`Subgraph(graph: g2)` with `g2 = Graph(shared: g1)`) stops the engine with `the parent subgraph was invalidated`, because the handle looks at an empty table of subgraphs; native makes it. `IndirectAttribute.source` is `mutating` in the engine and `nonmutating` in native. Found by the Gemini round on `fc39a9e`. `makeSubgraph`, `withCurrent`, `isValid`, `isLive` and `liveSubgraphCount` of a shared handle now use the table of the primary graph (`SharedHandleSubgraphTests`); the `mutating` setter and other methods that read the table of the handle directly were not reviewed one by one. | Fixed for the subgraph calls; the rest open. |

## Not measured or pending

- **Shared contexts, observers and reflection in the fuzzer.** Contexts made with `Graph(shared:)` (counters, update callbacks, a context released while it owns subgraphs), attribute observers (`onInvalidation`: writing the source of an indirect delivers the notice of the source, as measured in `ver39`) and subgraph observers (a second observer on one subgraph), and `Metadata`/`TupleType` in the middle of a sequence, are not generated yet. Prompts: `plan/gemini/PROMPT-BLOQUE-3-*` and `PROMPT-BLOQUE-4-*`.
- **`ver40` (cancellation, native only).** A `StatefulRule` sees its input as changed again after a cancelled run; a rule that is cancelled with no value and no assignment stops; `invalidateValue()` leaves `valueState` 219 and 217 after a cancelled run; an edge read for the first time in a cancelled run stays and no earlier edge is dropped; two chained rules that cancel; `Subgraph.update` with several flags clears the dirty flag of the subgraph while a cancelled rule stays at 89, and a cancelled node can run twice when a parent visits it. Not yet run on the engine.
- **The page table and the edges.** `ver38` gives exact offsets after rules with 1 to 20 inputs (the edges take 16, 24, 40, 80 and 160 bytes of the page), not modelled yet: difference 12.

- **Deferral of invalidations while a main-thread handler is installed:** measured and re-run on both sides (`ver11a`, `ver12a`, `ver13b1` to `ver13b4`,
  level **O**): everything asked for inside the body of `withMainThreadHandler`, also inside a nested `withoutSubgraphInvalidation` or a nested handler,
  waits and is not delivered when the body ends. An external invalidation, `update(flags:)` and `forEach` deliver it; reading a trivial rule does not.
- **Where `Subgraph.update`, `withoutInvalidating` and a context invalidation deliver** is known from the native code; only `forEach` was measured on
  both sides.
- **`Metadata.forEachField`:** measured and re-run on both sides (`ver11d`, `ver12d`, `ver13b6`, `ver13b7`, level **O**) for structs, classes, enums (payload
  cases numbered by position, no-payload cases skipped, generic, nested and indirect payloads), tuples, closure and existential fields. Not found: a
  field type that makes the walk stop, so `continueAfterUnknownField` has no observed effect.
- **`Rule.cachedValue` options.** The five option bits showed no observable effect on values or evaluation counts in any scenario, so the engine
  accepts and ignores them. Whether they matter in other situations (for example while an update is running, on edge flags) is unknown.
  A hash collision with a different body pointer in `_cachedValue` was not measured either.
- **Main-thread handling beyond the single-thread case.** The Swift API only creates main-thread rules, so a rule without the main-thread bit
  was never measured, and the handler was never measured dispatching to another thread.
- **`AnyAttribute._bodyPointer` of an input.** Only "a valid pointer" is established, because the body of an input stores nothing.
- **Some abort messages** were read from the native framework's logic and not observed in a run (the message for `indirectDependency` on a direct
  attribute, and for an offset read out of range). The engine stops in both cases.
- **Direct oracle runs of the newer APIs.** Cached values, the main-thread handler, output values, `AnyAttribute` introspection and the flag defaults
  are at evidence level **M**. Running them on both sides needs adapter code for the Apple-only API spellings; until then the unit tests are the
  engine side of the comparison.
- **Independence of `flags` and `comparisonMode` in one direction.** Overriding `flags` leaves the mode alone (measured); overriding the mode to a
  value other than the default and checking `flags` was not (the probe overrode it with the default).
- **Windows.** The Windows code paths (thread-local storage and locks through `WinSDK`) are written, but everything on this page was verified on
  macOS arm64 only.
- **Part of the probe source was lost.** The probe's scenario files for the first rounds of the newer APIs were overwritten by later rounds, so
  those scenarios cannot be re-run as they were. Their measured lines are preserved as comments in the unit tests.

## Engine-only features

These have no native counterpart, so no parity claim is made: resumable rules (`makeResumableRule`), the stack-budget guard for nested closure
updates, and the performance work behind the benchmarks in the README. They are covered by the engine's own depth and performance tests.

## Out of scope

- **Debug, tracing, profiling, archiving and tree recording** (`startProfiling`, `archiveJSON`, `beginTreeElement` and similar).
- **`Graph.typeIndex`**, the profiling functions (`startProfiling`, `stopProfiling`, `resetProfile`), `archiveJSON` and the tree-recording functions are the 11 references of the compile audit that do not resolve. `Graph.typeIndex` and 22 other symbols that appear in the Swift interface and header set used for the probe but **do not exist in
  macOS 15.8.3**. The interface came from a newer SDK. Each was checked against the system library of the reference machine. The C functions are
  `AGGraphCreateIndirectAttribute3`, `AGGraphSetIndirectAttribute2`, `AGGraphExternalMallocZone`, `AGGraphVMRegionMallocZone`,
  `AGMallocZoneGetCurrentSwiftMetadata`, `AGOverrideEqualityForTypeDescriptor` and `AGSubgraphMove`; the Swift ones include the `_External` type.
  The engine keeps a `_External` type from that interface; it is harmless.

## Reproducing the comparison

The probe is a small Swift package with two build modes: one links Apple's framework, the other links this package. The scenario names, the
number of runs and the comparison rules are as described above. A scenario is accepted only if it changes one factor with respect to its reference
scenario and the engine and the native outputs agree in debug and release over three runs. The probe itself is a development tool and is not part
of this package.

The engine's own checks run with:

```bash
swift test                                              # full suite, debug
swift test -c release -Xswiftc -enable-testing --filter Depth   # stack-depth contract in release
```

## Verificación adicional del relevo GPT — 2026-11-28

Base `0992676`, rama `gpt/continuacion`. Esta actualización no reejecuta ni amplía por suposición
las 211 trazas históricas: verifica las correcciones siguientes con escenarios dedicados y con
regresión diferencial contra el motor anterior.

- `Graph(shared:)` informa su `contextID` propio y los contadores `updates` y `transactions` del
  grafo primario. `setNeedsUpdate` y el registro de callbacks usan el contexto del asa.
- `call_update` limpia la solicitud global y la de cada contexto antes de entregar el callback.
  `Subgraph.update` lo entrega antes de seleccionar atributos, incluso sin flags coincidentes.
- Un offset de un input no suma actualizaciones ni transacciones; el offset de una regla cuenta
  solo la fuente. La resolución de sus orígenes es iterativa, con prueba de 20.000 offsets.
- Ocho escenarios, tres repeticiones, debug y release: **48 pares nativo/motor idénticos**.
  El UUID del framework cargado coincide con el binario desensamblado:
  `B8871E2F-044F-31C5-944E-9655E0979E9A`.
- Suite completa: **883 pruebas en debug y 882 en release sin paralelismo, 0 fallos**. La primera
  ejecución paralela de release superó cuatro límites de tiempo; no se cambiaron límites ni
  expectativas para la ejecución completa sin paralelismo.
- Regresión de creación y liberación de 10.000 subgrafos frente a `0992676`, mediana de tres:
  **9,44 → 9,20 ms** y **18,39 → 18,08 ms**, dentro del límite de +10 %.
- Matrices A/B/C: **192/192** (88 retornos y 104 terminaciones en ambos lados), **80/80**, **135/135**;
  ver24 **25/25**, ver25 **129/129**, ver26 **33/49** (las 16 diferencias históricas de páginas),
  ver33 **40/40 líneas válidas por variante**, excluyendo la consulta a un atributo destruido.

Campaña nueva: **140.000 pares con límite de 40 operaciones**, siete fases, dos rangos y dos
configuraciones. Otros **20.000 pares de 80 operaciones** conservan solo 4863 y 6786.

| Fase | Debug 0–4999 | Debug 200000–204999 | Release 0–4999 | Release 200000–204999 |
|---|---:|---:|---:|---:|
| DEFAULT | 0 | 0 | 0 | 0 |
| INDIRECT | 0 | 0 | 0 | 0 |
| VALUES | 102 | 97 | 91 | 88 |
| RESUMABLE | 0 | 0 | 0 | 0 |
| CANCEL | 0 | 0 | 0 | 0 |
| CACHED | 6 | 7 | 6 | 7 |
| ALL | 4 | 1 | 4 | 1 |

Se ejecutó **un proceso por semilla**. Los scripts históricos conservados usaban bloques de 200 o
250 y reiniciaban después de un aborto: la ventana fría de comparación vuelve a abrirse mucho
más a menudo en este modo. Las cifras de VALUES no son directamente comparables con la lista
histórica de una o dos semillas. En la campaña nueva sus diferencias son solo de contadores de
evaluación. ALL añade 202162 por ese mismo patrón (`out=3`, distinto `ec`).

Las **217 diferencias de debug y 197 de release** se contrastaron con `0992676` usando la misma
traza nativa guardada: **las 414 trazas del motor anterior y del nuevo son idénticas; 0 regresiones
nuevas**. CACHED sigue limitado a las 13 semillas del relevo. No se convirtieron esas diferencias
conocidas en afirmaciones de paridad.

La hipótesis del relevo de conservar `_dirty_flags` al reciclar un subgrafo no se implementó:
las sondas de creación tras invalidación explícita o liberación devuelven un subgrafo limpio y
el constructor nativo limpia ese campo. Falta el escenario de una ruta distinta de reciclado.
Los otros métodos de asas compartidas y el setter mutating de `IndirectAttribute.source` siguen
pendientes de revisión; estas correcciones no cierran toda el área.

Método, trazas, fuentes conservadas, hashes y pendientes concretos:
`docs/AttributeGraph/CONTINUACION-GPT-BLOQUE1.md` y
`tools/GraphContinuationProbe/Results/Block1-2026-11-28/` en el SDK.


## Actualización de subgrafos — 2026-11-29

- Pruebas nuevas rojas sobre `0c7b23d`: nueve aserciones fallidas; verdes después. Incluyen 20.000 niveles.
- Suite completa sin paralelismo: **887 debug / 886 release**, cero fallos.
- Oráculo G2 y enlace tardío: **96/96 observaciones**, tres repeticiones por configuración.
- Fuzzer: **140.000 pares de 40 operaciones** y **20.000 de 80**, proceso por semilla. DEFAULT, INDIRECT, RESUMABLE y CANCEL: cero diferencias en ambos rangos y configuraciones.
- CACHED: 6/7 por rango; ALL: 4/1. VALUES: 104/102 debug y 93/88 release, ventana fría nativa. Las **423 diferencias** de 40 operaciones tienen exactamente la misma traza con el motor anterior; cero regresiones nuevas. A 80 operaciones solo 4863 y 6786, también idénticas al anterior.
- Matrices A/B/C y ver24/25 conservan sus resultados; ver26 conserva 33/49 y sus 16 diferencias; ver33 conserva las 40 líneas válidas por variante, con diagnóstico separado de atributos destruidos.
- Medianas de tres benchmarks intercalados: creación **8,57 → 8,50 ms**, liberación **16,56 → 16,56 ms**. Ambas cumplen el límite de +10 %.
- Los 241 archivos de Sources/Tests coinciden por SHA-256 entre compilaciones y al final.

Evidencia: `tools/GraphContinuationProbe/Results/Block2-2026-11-29/`. Los primeros logs rojos contienen además dos fallos de limpieza del fixture compartido; el log `red-correct-fixture.log` usa el fixture corregido contra el commit anterior y conserva solo las nueve aserciones pertinentes.

## Pendientes

Barrido C1 de caché; valueState 25/8/89; doble evaluación mediante indirecto; aristas/diferencia 12; fase de reflexión. Sigue sin confirmarse el supuesto de flags conservados al reciclar subgrafos; faltan fases completas de contextos compartidos y observadores. Este bloque cierra la regla medida de actualización por subgrafo, no el motor entero.


## Actualización C1 — 2026-11-29

- Test rojo previo: falla únicamente el caso de flags coincidentes; después de la corrección pasan ambos casos y la limpieza final. Los logs conservan además el fallo intermedio de doble liberación.
- Suite completa sin paralelismo: **888 debug / 887 release**, cero fallos.
- Sondas C1, G2 y enlace tardío: **126 observaciones idénticas**, tres repeticiones en ambas configuraciones. C1 aporta 30 observaciones.
- Campaña completa: **140.000 pares de 40 operaciones**, más **20.000 de 80**. DEFAULT, INDIRECT, RESUMABLE y CANCEL: cero diferencias en ambos rangos/configuraciones. A 80 operaciones solo 4863 y 6786, idénticas a la base.
- CACHED baja de **6/7 a 4/4** por rango, igual en debug/release. Resueltas **893, 2675, 202210, 202580, 204017**. Restan **1164, 3362, 4057, 4787, 201456, 203523, 203605, 203892**.
- VALUES: 96/98 debug y 94/86 release, ventana fría de contadores. ALL conserva 4/1. Las **207 diferencias debug y 193 release** producen exactamente la misma traza con `8755b54`: **cero regresiones nuevas**. Las ocho diferencias CACHED también se comprobaron en una campaña dirigida adicional de 20.000 pares; no se suman a la campaña principal.
- Matrices A/B/C y ver24/25 sin regresiones; ver26 conserva 33/49 y ver33 sus 40 líneas válidas por variante. Se conservan los diagnósticos históricos de atributos destruidos.
- StressBenchmark, medianas de tres corridas intercaladas: creación **9,65 → 9,70 ms**, liberación **18,01 → 17,87 ms**; dentro del límite de +10 %.
- SHA-256 de los **242 archivos Sources/Tests** idéntico entre compilaciones y al final.

La primera sonda tocaba una entrada con `cachedValueIfExists` antes del fallo: esa consulta revive la entrada y ocultaba el reciclaje. La sonda final solo consulta después. Los resultados no se presentan como eliminación inmediata de entradas al recorrer.

## Pendientes

Siguiente: reglas valueState **25/8/89**. Después: doble evaluación mediante indirecto cancelado, aristas/diferencia 12 y fase de reflexión. Las ocho diferencias CACHED siguen abiertas; C1 no las resuelve. Sigue sin confirmarse el supuesto de flags conservados en subgrafos reciclados y faltan fases completas de contextos compartidos y observadores.

Evidencia conservada: `tools/GraphContinuationProbe/Results/Block3-2026-11-29/`.


## Actualización de valueState — 2026-11-29

- Tres tests rojos originales: nativo 25/8/89 frente a motor 9/9/88. Prueba de 20.000 aristas también roja sobre la base. La invalidación explícita tuvo una prueba roja adicional sobre el intento intermedio. Los cinco tests pasan con la implementación final.
- Suite completa sin paralelismo: **893 debug / 892 release**, cero fallos.
- Oráculo: **150 observaciones idénticas**, tres repeticiones por configuración; incluye estados, C1, G2 y enlaces tardíos. Estados aporta 24 observaciones.
- Fuzzer principal: **140.000 pares de 40 operaciones y 20.000 de 80**. DEFAULT, INDIRECT, RESUMABLE y CANCEL: cero diferencias en ambos rangos y configuraciones. A 80 operaciones solo **4863 y 6786**, con trazas idénticas a la base.
- CACHED: **1/2 diferencias por rango**, frente a 4/4. Quedan **1164, 203605, 203892**; resueltas **3362, 4057, 4787, 201456, 203523**.
- ALL: **2/1**, frente a 4/1. Quedan **1447, 3904, 202162**; resueltas **1740 y 4787**. 202162 continúa como diferencia fría de contador.
- VALUES: **101/100 debug, 92/88 release**, ventana fría nativa. Las **207 diferencias debug y 186 release** de la campaña completa producen exactamente la misma traza con `1e85d63`: **cero regresiones nuevas**. Las campañas dirigidas adicionales de CACHED/ALL no se suman a los 160.000 pares principales.
- Matrices A/B/C y ver24/25 sin regresiones; ver26 conserva 33/49 y ver33 las 40 líneas válidas por variante, con diagnósticos separados de atributos destruidos.
- StressBenchmark, medianas de tres corridas intercaladas: creación **9,85 → 9,93 ms**, liberación **18,70 → 18,64 ms**. Ambas dentro del límite de +10 %; ningún caso del benchmark falló.
- SHA-256 de los **243 archivos Sources/Tests** idéntico entre ambas compilaciones finales y al terminar la campaña.

## Intentos intermedios

El primer cambio trataba igual la mutación y la invalidación explícita; una sonda adicional mostró la distinción y se corrigió antes de la validación final. El primer recorrido del bit heredado revisaba ramas ya marcadas: una muestra de pila identificó el coste en la prueba de escrituras. Se sustituyó por propagación incremental dentro de este arreglo. La prueba de 500 escrituras pasó de unos 692 ms en el intento intermedio a unos 58 ms en la suite final. Esto no es una pasada general de optimización ni una afirmación estadística frente a la base.

Los logs y compilaciones sin prefijo `final` son diagnósticos intermedios y **no** se usan para las cifras finales anteriores. La campaña final se recompiló y repitió después de los cambios.

## Pendientes

Siguiente: doble evaluación de una regla cancelada leída a través de un indirecto. Después: aristas/diferencia 12 y fase de reflexión. Las tres diferencias CACHED y las tres de ALL siguen abiertas. También siguen pendientes las fases completas de contextos compartidos/observadores y el supuesto no confirmado de flags conservados en subgrafos reciclados.

Evidencia: `tools/GraphContinuationProbe/Results/Block4-2026-11-29/`.
