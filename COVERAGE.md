# API coverage and native parity

This document says what `SwiftAttributeGraph` implements, how closely each part behaves like Apple's `AttributeGraph.framework`, and what is
still open or was never measured. It is a status report, not a promise: where parity was not measured it says so.

- **Reference:** the `AttributeGraph.framework` that ships with **macOS 15.8.3** (build 24H241, Apple Silicon). It is the only reference used for
  measurements. APIs that exist only in a newer SDK are out of scope (see [Out of scope](#out-of-scope)).
- **Estado verificado:** 2026-12-03, macOS arm64, commit `a2737f2`. Las instantáneas inferiores conservan sus fechas y se leen como historial; el estado integrado actual se resume aquí.

Las tablas y campañas con fecha anterior describen el estado de ese momento. Para resolver diferencias con el resumen actual, prevalecen las filas de estado vigente y el commit `a2737f2`; en particular, #6, #12 y #18 ya están integradas.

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
| Oracle scenarios | **211 historical scenarios** are the 2026-11-27 baseline; later additions are recorded separately below and in `docs/AttributeGraph/ESTADO-GRAFO.md` (counts overlap and are not summed here). |
| Differential fuzzer (40 ops, residuals medidos) | `CACHED`, `DEFAULT`, `INDIRECT`, `RESUMABLE`, `CANCEL` y `ALL`: 0 diferencias en las campañas registradas tras las correcciones de páginas y reciclaje en `a2737f2`. `VALUES` conserva únicamente diferencias `ec-only` de la ventana fría asíncrona (#14); sus cantidades varían entre campañas. No es una afirmación de identidad completa. |
| Engine unit tests | **1107 Debug / 1106 Release**, sin fallos y con 5 incidencias conocidas; `Performance|Depth` 52/52 en Release. Verificación registrada para `a2737f2`. |
| Public declarations of the native Swift interface | **Última auditoría de compilación: 2026-11-28.** `tools/Scripts/audit_api.py` produjo 177 referencias resueltas de 188 funciones y propiedades (176 directas y `Attribute.validate`, que el script reporta como diferencia de firma por cómo asigna la declaración nativa a un tipo). Las otras 11 se clasificaron fuera de alcance en esa revisión. No se ha repetido el inventario completo desde esa fecha. |

How the API count was made: a Swift file with one reference per function and property of the native Swift interface (with its argument labels) is
compiled against the engine. An error saying the member does not exist is a gap; any other error (a generic parameter that cannot be inferred, an
instance member used on its type) means the name resolves. Counting names in the sources does not work for `init`, `subscript` and common names such
as `description`, and an earlier version of this page used it and claimed 251 of 252; that figure was wrong. Initializers and subscripts are not covered by this compile audit: initializers were checked one by one when the creation API was added (not re-run since), and the `cov79-a-*` oracle scenarios cover the subscripts. A reference that resolves says nothing
about behaviour: the evidence levels below are the statement about behaviour.

## Fuzzer notes

The full-graph fuzzer (`GraphFuzzer.swift` of the probe) generates deterministic sequences and compares complete native and engine traces; aborts count as equal only at the same operation. It avoids accepted undefined/invalid operations and has extension phases for indirect and offset attributes, non-integer values, resumable rules, cancellation and cached values. Dedicated probes also compare shared contexts/observers (23 matching lines) and reflection (`Metadata.forEachField`, 14 matching traces on macOS); those areas are not generated in randomized fuzzer sequences. The 40-operation residuals `CACHED` 1164, 203892 and 203605 and the 80-operation `forEach` order differences 4863 and 6786 came from the room the native edge vectors take in the pages, which the engine now counts (#12); the three `ALL` seeds were the cold first write (#14). Indirect, cancellation and resumable phases have no new differences in the campaigns recorded in `ESTADO-GRAFO.md`. The value-state and indirect-cancellation fixes are covered by commits `6633494`, `07ec88e` and regression-test commit `de1bb7b`.

## Parity by area

| Area | Implemented | Evidence | Notes |
|---|---|---|---|
| **Subgraph lifetime, hierarchy and invalidation order** (create, link, unlink, release of the last handle, shared children, children in other contexts, tags, parents, observers) | Yes | **O** | Hundreds of observations in the scenarios plus the fuzzer. Releasing the last handle invalidates the subgraph, as natively. Invalidations a rule asks for are delivered where native delivers them: not when the read ends, but in the next explicit update, invalidation, `forEach`, end of a deferral or invalidation of a context, most recent request first. |
| **Graph contexts** (shared contexts, context ids, update and invalidation callbacks, needs-update state) | Yes | **O** | |
| **Reads, writes, dirty and pending state, version cuts, prefetch, transactions, deadline, cooperative cancellation, diamonds** | Yes | **O** | |
| **Cold dependency chains** (first evaluation of a deep chain) | Yes | **O**, plus engine depth tests | The engine adds a stack-budget guard and resumable rules, which have no native counterpart (see [Engine-only features](#engine-only-features)). |
| **Indirect, offset, weak, optional and erased attributes** | Yes | **O** | Includes `unsafeCast(to:)`, dynamic member lookup on `WeakAttribute` and `OptionalAttribute`, and the casts of `AnyOptionalAttribute` and `AnyWeakAttribute`. |
| **Comparison** (`compareValues`, `ComparisonMode`, `ComparisonOptions`) | Yes | **O** | Mode 3 has the native cold first request: the first comparison of a type in the process (a `compareValues` call in any form, or a write to an `Attribute(value:)` input) compares bytes and every later one uses `==`; the engine publishes the layout right after that miss, native whenever its background queue runs (#14). Native's Swift `compareValues` always adds the copy-on-write bit, so `options: 3`, `0x103` and `mode:` share one entry; the layout cache is keyed by type and mode, as native's (2026-12-03, `LayoutCacheKey-2026-12-03`, `CompareValuesLayoutTests`). A rule's output is compared in its `comparisonMode` (`Rule` and `StatefulRule` created with `Attribute(_:)`), each mode with its own entry and cold first request: mode 3 shares inputs' entry (`RuleComparisonModeTests`). Mode 2, a rule's default, has its own entry and cold first request: a default rule's output and `compareValues` in mode 2 share it, and a non-POD `Equatable` type compares bytes once and then uses `==`; the engine's own `makeInput`, `makeRule` and `makeStatefulRule` with an explicit policy stay warm (`ModeTwoColdLayoutTests`). `__AGPrefetchCompareValues` asks for the same entries (type, low byte of the options) and warms them: null while cold, `1` when the ready layout is the bytes, otherwise an opaque pointer, as the layout says (`PrefetchCompareValuesTests`); its `priority` changes nothing. A type that is not compared with its `==` (not `Equatable`, or POD below mode 3) is compared by the shape of its type, as native's layout builder: field by field, enum tag and payload, `indirect` payloads and existentials as what they hold from mode 1, each with its own cold first request; building a layout warms its fields' entries (`ComparisonLayout`, `FieldLayoutComparisonTests`, `Results/FieldLayout-2026-12-03`: 35 shapes and 19 cold sequences equal). Not modeled: the mode of `cachedValue`, `Map` and `Focus` bodies, `AGOverrideComparisonForTypeDescriptor`, `AG_PREFETCH_LAYOUTS`, the second table of `==` overrides, retroactive conformances, native's limit of 7 nested enums, a function's context and `any Error`. |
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
| **`Subgraph.forEach` and the order of visit** | Yes | **M** | Measured in `ver15a` and `ver15b`: a flag mask matches when it shares at least one bit with the attribute's flags, in `intersects`, `forEach` and `update` alike (same on both sides). Native visits the attributes of a subgraph in the reverse of the order their flags were set (not of their creation); the engine now does. Native keeps the nodes of a subgraph in pages of 512 bytes (24 of header) and visits the newest page first, then each page in the reverse of the order the flags were set. A node takes 28 bytes plus its body (aligned to the body; a body larger than 128 bytes, or one that is not bitwise takable such as a struct with a `weak` reference, is kept apart and the node holds a pointer of 8), which gives 17 nodes per page with no body, 12 with a body of 8, 10 with 16, 7 with 32 and 3 with 128 (`ver25`, 40 sizes measured, all consistent). The switch to the pointer is exactly at 129 bytes. An input is its node (28 bytes) followed by its value, allocated apart and aligned to the value, so the node can fit in a page when the value does not (inputs of 24 and 32 bytes aligned to 8 and of 64 bytes aligned to 1 fit one more than a size-only count says). The engine places each node in the same way, and the value of a rule when it first runs. The pages come from one table per graph, in which a subgraph takes a page when its next allocation does not fit in the one it is filling and gives all of them back when it is freed, the lowest free page first (`ver35`, `ver36`); a node's identifier is its page times 512 plus its position (the first node of a graph is 536), the slot of a freed node is given only to the next node that lands at the same identifier, and `Attribute` and `AnyAttribute` compare by that slot, not by generation, as native does (`NativeOffsetTests`, `ReusedAttributeIdentityTests`). What a page leaves at its end, and the old block of an edge vector that moved, is a free block that a later request of exactly its size takes (the most recent one whose start is aligned; `zone::alloc_bytes_recycle`), so the 8-byte value of the 13th `Int` input goes to the end of the first page (`ver37`); the edge vectors of a node take room in the pages of its subgraph (5 bytes an input, 4 an output, two first and doubling; `EdgeVectorPageTests`); and the observers of a subgraph take 24 bytes of its first page. Native shares the page table among every graph of the process and the engine keeps one per graph, so what another graph does cannot move an identifier; `ver25` (129 cases) and matrix C (135 cells) agree with native. Setting the flags of an attribute that already has some, or changing them, keeps its place; clearing them and setting them again moves it to the front (`ver16a`, same on both sides). `forEach` does not go down into a child that lives in another context, nor into what is below it, although `intersects` counts it (`ver16`, seed 5022, and the decompiled `Subgraph::apply` of 15.8.3, which pushes the children only of the subgraphs it processes). |
| **`Subgraph.update(flags:)` delivery** | Yes | **M** | Native delivers the pending invalidations after each subgraph the walk processes, not only at the end (decompiled `Subgraph::update` of 15.8.3; fuzzer seed 4083). Implemented; the update walk of the engine is still not the stack walk of native, and the context rule of `forEach` was not checked for `update`. |
| **`addInput` on inputs and on existing edges** | Yes | **M** | Found by the full-graph fuzzer (seeds 1419, 19905, 1995, 24432, 62457). An input that was given an edge is not brought up to date when it is read from outside a rule (its sources are not evaluated), so writing it afterwards stops the program (`ver14b3b`, `ver19a3`); read from inside a rule it is brought up to date and its edges are dropped (`ver19a4`, `ver19a12`, seed 12182). Adding an edge that already exists moves nothing, so the rule still runs again after its input changed. Implemented from the fuzzer traces and the matrix `ver19a`; `ver20a`, `ver20b` not re-run on both sides. |
| **Pending invalidation and the inputs of a rule** | Yes | **M** | Native does not bring up to date an input whose subgraph waits to be invalidated when it checks the inputs of a rule: it counts it as changed and runs the rule (decompiled `UpdateStack::update` of 15.8.3; fuzzer seeds 76354 and 127117 matched with it). The first version skipped every such input and broke 11 sequences that gave the right value before (seed 1258: the value was stale); it now skips only an input that has no value yet, which fixes both families on the seeds compared with the previous engine. No isolated scenario tells the two cases apart yet. |
| **Writing a rule or an input** | Yes | **M** | Native `value_set` stops (`can only set initial value of computed attributes`) only when the attribute has at least one input edge and already has a value (decompiled 15.8.3; matrix A of the oracle, 16 cells). So an input that was given an edge cannot be written, a rule that has not run can be given a value and still runs on its next read (its result replaces the value), and a rule that read something cannot be written. The engine used to stop on every write to a rule. Re-measured on 2026-12-03 with `setValue(_:)` and both setters (`WriteParity-2026-12-03`, 41 cases, Debug = Release): after the fixes of #19, #20, #21 and #22 equal. |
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
| 6 | **Recycling a cache entry** reuses the node natively (`Subgraph::cache_fetch`, 15.8.3 `0x1b1a5d7b0`: `remove_all_inputs`, `state \|= 3`, `Node::update_self`), and in the engine since commit `a2737f2`: the new body goes into the same node, which keeps its identifier and generation (a handle to the old entry is equal to the new one), its value (the body of the new key sees `hasValue` and the old value through `context`), its flags and the room of its edge vectors, and is marked dirty and pending (`CacheRecyclingTests`, measured natively in Debug and Release). This also makes the identifiers of `CACHED` 203892 identical to native. The native same-offset control (`536 → 536`) returns the cached value, so the cache key still has no generation. | Closed for the measured cases in `a2737f2`. |
| 8 | **`Rule.attribute`, `Rule.context`, `StatefulRule.attribute` and `StatefulRule.context` read outside a rule** return a meaningless identifier natively (`#4235821056` in the runs, no abort). The engine stops with a message. | Intentional. |
| 7 | **Casting an erased offset attribute** returns another identifier than the erased attribute. Natively the identifier was not compared. | Not measured. |
| 9 | **Reading, from a live rule, an attribute whose subgraph was invalidated** stops the program in the engine. Native stops, crashes (`SIGBUS`, `SIGSEGV`) or reports a false cycle in nine scenarios built for it (`ver17a0` to `ver17a9`), and returns `0` only for a rule with no inputs; the fuzzer found sequences where it returns `0` or the previous value. What it does depends on what is left in the freed slot: undefined behaviour. | Intentional. |
| 10 | **Order of the notices when pending invalidations and handle drops mix in a tree with shared children** (`ver15c2` to `ver15c5`, `ver16c1` to `ver16c4`). Cause found for the diamond (`ver16c2`): the engine rearranged the children at the moment of the request, and native only does it when it delivers it (`invalidate_and_delete_` and `invalidate_now` of 15.8.3). The diamond fix has a unit test. The recovered `ver16c1`, `ver16c3` and `ver16c4` probes also matched at `ec87ae9` in three runs per build mode, with `SubgraphLease` reproducing invalidation on handle release on the engine side. The reruns are recorded in `6ce2a30` and [§10 of the audit](AUDITORIA-INTEGRAL-PARIDAD-2026-12-02.md#10-reejecución-de-cascadas-ver16c1c3c4--ec87ae9). | Rerun complete for `ver16c1`, `ver16c3` and `ver16c4`. |
| 11 | **Writing an attribute that was given an input with `addInput`**: native stops with `can only set initial value of computed attributes`, except in two sequences (`ver19a4`, `ver19a12`: the source changed and the attribute was read from inside another rule before). The engine stops in all of them. The condition natively depends on internal node fields not decoded; the case is rare (nothing writes an attribute it gave an input). `ver19a8` (the source is a rule that never ran, then `mutateBody`, a read from a rule and the write) still differs: native stops, the engine writes. | Accepted. |
| 12 | **Room of the edge vectors in the pages.** In commit `a2737f2` the engine counts the room native gives the edge vectors in the pages of a subgraph (`add_input`, `realloc_bytes`, `alloc_bytes_recycle` of 15.8.3) and keeps an exact-size free list; the edges themselves stay in separate arrays. This closes `CACHED` 1164, 203892 and 203605 and the 80-op `forEach` order differences 4863 and 6786 (reduced cases in `tools/GraphContinuationProbe/Results/CachedResiduals-2026-12-03/min`, identical in Debug and Release). Not modeled: the dedicated pages of requests over 0x100 bytes (vectors of more than 51 inputs or 64 outputs, and the 280-byte node cache, which the engine keeps as 320 bytes in the page), and the room of edges of indirect nodes. `37437` and `172746` were not re-measured. See `docs/AttributeGraph/AJUSTE-ESPACIO-ARISTAS.md`. | Closed for the measured cases; limits listed. |
| 13 | **The page table is per graph.** Native keeps one table of pages for every graph of the process, so a graph can take a page that another one freed; the engine keeps one per graph, so what another graph does cannot move an identifier. Equality of two handles of different graphs differs only in a case that is not reachable (handles carry the tag of their graph). | Accepted. |
| 14 | **Comparison of what is written to an input is by bytes while the layout of the type is cold, and by `==` once it is ready** (native, `ver31`, `ver32`: cold and warm give different results, and the layout is built in the background, so it depends on time). The engine models the first cold miss deterministically and publishes its layout immediately; the native publishes asynchronously, so later writes can still compare bytes depending on timing. Remaining VALUES differences are ec-only and variable between runs; with AG_ASYNC_LAYOUTS=0, none were observed. See commit 95717af and the current summary above. **Checked on 2026-12-03:** all 48 saved ec-only differences (35 seeds, 20 runs each in Debug and Release with 8 at once) diverge first at the `changed` of one write whose old and new value tell bytes from `==`, with every earlier event equal; none is a different order (`tools/GraphContinuationProbe/Results/ValuesTrace-2026-12-03`). Native queues the layout with `dispatch_async_f` on `dispatch_get_global_queue(-2, 0)` (15.8.3 `0x1b1a62db0`). **Engine option (2026-12-04):** `SAG_BACKGROUND_LAYOUTS=1` builds layouts on a background queue of utility quality of service as native does (a pending entry has no layout, synchronous or not; read in C); off by default, so the engine stays deterministic. With it, every untraced engine output of the 35 seeds is one native also gave, and later writes that tell bytes from `==` compare bytes 54 % of the time in Debug (native 42 %) and 74 % in Release (native 68 %) (`BackgroundLayouts-2026-12-03`; `Parity/BackgroundLayoutQueueTests.swift`). Off, the comparison and layout suites and every VALUES output match the engine before the option; `-2` is the same queue as `.utility` on macOS 15.8.3. Not modeled: native's priority heap (internal requests ask with 0). **2026-12-04:** `Graph::intern_type` (15.8.3 `0x1b1a5428c`) asks for the layout in `flags & 3` when a type is interned, but only with `AG_PREFETCH_LAYOUTS` (off by default; read in Ghidra, not with async layouts as said before). With `SAG_BACKGROUND_LAYOUTS=1` and that variable the engine does the same when a graph creates a `NodeType` with a native mode; on the 35 seeds with both variables, engine runs with an output native never gave fall from 19/64/0/19 to 5/7/0/3 of 700 (Debug and Release, untraced and traced; `BackgroundLayouts-2026-12-03/prefetch`); with 60 more runs of the 6 seeds left, every engine output is one native also gave (`prefetch/residual`). | Accepted. |
| 15 | **`valueState` of inputs/rules after dirty propagation, mutation and cancellation** had measured differences (25/8/89). The fixes are in `6633494`, and the cancelled-rule-through-`IndirectAttribute` regression is covered by `07ec88e` and test commit `de1bb7b`. The suites after those fixes passed with 894 Debug and 893 Release tests. | Closed for the measured cases. |
| 16 | **Cached lookup residuals in the 40-op campaigns** (`CACHED` 1164, 203892, 203605): closed on 2026-12-03 by the edge-room accounting (#12), and the identifiers of 203892 by the reuse of the recycled node (#6); `CACHED` has no differences in Debug or Release. The `ALL` seeds 1447, 3904 and 202162 were closed earlier with the cold first write (#14). | Closed. |
| 17 | **A subgraph made through a shared graph handle** (`Subgraph(graph: g2)` with `g2 = Graph(shared: g1)`) previously stopped the engine with `the parent subgraph was invalidated` because the handle looked at an empty table of subgraphs. Native created the subgraph. `IndirectAttribute.source` is `mutating` in the engine and `nonmutating` in native. Found by the Gemini round on `fc39a9e`. `makeSubgraph`, `withCurrent`, `isValid`, `isLive` and `liveSubgraphCount` of a shared handle now use the table of the primary graph (`SharedHandleSubgraphTests`); the `mutating` setter and other methods that read the table of the handle directly were not reviewed one by one. | Fixed for the subgraph calls; the rest open. |
| 18 | **The native size of the attribute types inside bodies and values.** `AnyAttribute`, `Attribute`, `IndirectAttribute`, `OptionalAttribute`, `AnyOptionalAttribute`, `RuleContext` and `AnyRuleContext` are 4 bytes aligned to 4 natively, and `WeakAttribute` and `AnyWeakAttribute` 8 bytes aligned to 4, none with extra inhabitants; in the engine they are 8 to 25 bytes aligned to 8. Native places the body of a rule and the value of a node in the page with the layout of the native type, so any body or value that holds one was placed differently and moved the identifiers made after it (`body-size`: 644 natively, 648 before; `body-border`, a body of 128 bytes natively and 136 in the engine, which native keeps in the node: 760 natively, 640 before). `NativeLayout.shape(of:)` lays the type out again as Swift does with the native leaves (structs, tuples, enums with one or several payload cases, measured on 55 types in `layouts` of `tools/GraphContinuationProbe/Results/CachedResiduals-2026-12-03/min`, Debug = Release), and `nativeBodyLayout(of:)` uses it, behind a per-graph cache (`NativeLayoutCache`). The raw cached path (`Rule._cachedValue`) keeps the rule as the body of its node, as native does: its layout, `_bodyType` and `_bodyPointer` (`raw-cached-body`, `raw-cached-border`, `raw-cached-type`). Tests: `Parity/NativeBodyLayoutTests.swift`. Limit: a non-generic enum with several payload cases whose payloads share spare bits (an attribute beside a class reference or an `indirect` case) is 8 bytes natively and 9 here; spare bits are not in the metadata (3 known issues in the tests). | Closed on 2026-12-03, except the spare-bit enums. |
| 19 | **The public setters `Attribute.value { nonmutating set }` and `Attribute.wrappedValue { nonmutating set }`** exist in native 15.8.3 (`$s14AttributeGraph0A0V5valuexvs` at `0x1b1a75640`, `wrappedValue.setter` at `0x1b1a75aec`; research interface: `{ unsafeAddress; nonmutating set }`) and were missing in the engine. Natively both end in the same `AGGraphSetValue` as `setValue(_:)`, drop its `Bool` and consume their argument. The engine now has both setters, as `setValue(_:)` without its result; `setValue(_:)` keeps its `Bool`. Measured with `setValue`, `value` and `wrappedValue` on 41 cases, 3 processes, Debug = Release: the three agree natively and in the engine, stops included (direct inputs, rules, indirect and offset attributes, writes during an update) (`tools/GraphContinuationProbe/Results/WriteParity-2026-12-03`). Tests: `Parity/AttributeSetterTests.swift`. | Closed on 2026-12-03. |
| 20 | **Writing from inside a rule body while the graph updates.** Native `value_set` (15.8.3 `0x1b1a56d78`) stops with `setting value during update` only when the update running on the thread belongs to the same graph (shared handles included; not inside `withoutUpdate`) and the written node has an output edge or is on the update stack (`.cold.1` `0x1b1a7e254`: `+0x14 > 0x1f` or bits `0xc0` of `+0`), after the `can only set initial value` check. The engine stopped on every such write; `beginWrite` (`Update/Graph+Update.swift`) now applies the same condition in the same order. Measured on 23 cases (inputs with and without readers, readers through indirect and offset attributes, a rule writing itself, rules that ran or not, shared and independent graphs, `StatefulRule`): equal except the offset case of #22, fixed the same day (`tools/GraphContinuationProbe/Results/WriteParity-2026-12-03`, `OffsetParity-2026-12-03`, `KeyPathOffset-2026-12-03`). Three older tests that expected every such write to stop now give the input a reader. Tests: `Parity/WriteDuringUpdateTests.swift`. | Closed on 2026-12-03. |
| 21 | **Writing a rule.** Native `value_set_internal` never touches the dirty bits of the node it writes (15.8.3, `0x1b1a54b5c`…): a rule that never ran stays dirty and runs on its next read; a rule without inputs that ran keeps the written value (reads 50, no rerun, state 88) until something dirties it; an invalidated rule stays dirty (219) and runs again; a rule with an input edge and a value stops, clean or dirty. The engine marked every written rule dirty and pending and ran it again (reads 7). `endWrite` now does it only on a first value, which is what keeps a never-run rule dirty. Measured on 13 cases and 2 more during an update, Debug = Release (`tools/GraphContinuationProbe/Results/WriteParity-2026-12-03`). Tests: `Parity/RuleWriteTests.swift`. Not measured: the slow write path (`setValueSlowly`, taken with partial edge comparison) does not re-dirty a rule given its first value; read in the code only. | Closed on 2026-12-03. |
| 22 | **Offset attributes.** Native `add_indirect_attribute` (15.7.9 C `0x18a8784b4`) adds an input dependency, an output edge on the source, only for a mutable indirect (`create_indirect_attribute`, the `IndirectAttribute` path); `_AGGraphCreateOffsetAttribute`, `…2` and `…3` pass `false`. So an offset never gives its source an output edge, and reading it outside a rule adds none; a rule that reads it has its edge on the source. **Fixed on 2026-12-03 for `unsafeOffset(at:as:)`:** the engine keeps its offset nodes and their edges, and the write check (`hasNativeOutputEdge`) counts an offset by its own outputs; the source of an offset never read or read only outside rules is written from a rule body as natively (`uoUnread`, `uoRead`, `uoChainRead`; `tools/GraphContinuationProbe/Results/OffsetParity-2026-12-03`; `Parity/OffsetWriteTests.swift`). **Fixed on 2026-12-03 for `subscript(keyPath:)` and dynamic member lookup (change 2):** a key path to a stored property (`MemoryLayout.offset(of:)` gives an offset: `\.a`, nested paths, chains, `\.self`) now makes an offset as natively; a computed property still makes a `Focus` rule, as natively. Measured equal to native (`OP` probe, Debug = Release, `tools/GraphContinuationProbe/Results/KeyPathOffset-2026-12-03/out-2`): the write from a rule body (`kpRead`, `kpNestedRead`, `kpChainRead`, `dynRead`), the node counter (`semCounters` `kb=+0`; `semInRuleApply` `nodes=+0`), the `valueState` of the source (`semRuleSource` 83/88, `semStates` 88/89/88) and the field comparison of #23 (`semMixed` equal to `semMixedUO`). Engine only: when the source has a policy of the engine with no native mode (`.viewValue`, `.stateWrite`, `.environment`, `.bits`, `.alwaysDifferent`), the offset edge compares the projected member with that policy, as the `Focus` rule did, instead of its bytes (`offsetMemberComparators`). Tests: `Parity/KeyPathProjectionTests.swift` and four write tests in `Parity/OffsetWriteTests.swift`, red in Debug and Release before. Not verified (per the user, the SwiftUICore and SwiftUI suites are left out): `GraphValue` projects with `[keyPath:]`, so its projections are no longer counted as nodes and are made in the graph of their source; the root view input (mode 2) is compared with the native layout. **Fixed on 2026-12-03 (change 3):** making an offset needs a current subgraph on the thread, as natively (`create_offset_attribute` 15.8.3 C `0x1b1a6d07c`: the zero-offset shortcut first, then `.cold.1` when there is none). A rule body has none of its own (it keeps what was current where the read came from), so projecting there from a read outside any subgraph stops. Measured equal (`kpNoSubgraph`, `uoNoSubgraph`, `semInRule` stop before `made`; `semInRuleApply`, `semCurrentInRule` unchanged; `KeyPathOffset-2026-12-03/out-3`); the engine exits with 133 (precondition) where native exits with 134. Tests: three exit tests and the zero-offset shortcut in `KeyPathProjectionTests`; five call sites in four unit test files that made offsets with the engine API outside any subgraph now make them under `withCurrent(rootSubgraph)`. Also open: an offset made outside the subgraph of its source can be written in the engine (`setValue` returns `true` and the source does not change) (`AttributeValueSetter-2026-12-03`). | Fixed on 2026-12-03 (`unsafeOffset`, `[keyPath:]`, creation with no subgraph); a write to an offset made outside its source's subgraph *open*. |
| 23 | **Comparison on an offset edge.** Native `mark_changed` (15.7.9 C `0x18a8845f8`) calls `compare_edge_values` (`0x18a8857a4`) for each reader edge through an indirect identifier: it compares the range `[offset, offset + size)` of the old and new value with `LayoutDescriptor::compare_partial` (`0x18a880e58`), using the layout of the source's type in the mode of its attribute type (`flags & 3 | 0x100`, fetched in the background). Fields inside the range are compared with the layout (`==`, enum tag and payload, nested fields, identity); a field the range cuts is compared by its bytes inside the range (`find_partial` `0x18a88665c` at the start, `Compare::operator()` `0x18a879c70` at the end); with no layout yet, and in the write that missed it, the bytes. The engine compared bytes always. **Fixed on 2026-12-03:** `NodeType.rangeEqual` and `ComparisonLayout.equalPartially`, with the mode of the native policy and the cold window of the write that missed (`layoutPending`); 11 cases measured equal in Debug and Release (`tools/GraphContinuationProbe/Results/OffsetCompare-2026-12-03`; `Parity/OffsetEdgeComparisonTests.swift`; `semMixedUO` of `OffsetParity-2026-12-03` now equal). The engine's own policies (`.viewValue`, `.stateWrite`, `.environment`, `.bits`, `.alwaysDifferent`) have no native mode and still compare bytes. Read in C, not measured: the same comparison for an `IndirectAttribute` with a declared size, and on the edge of a reader whose body is running; native nests the layout of some fields and compares by bytes a nested layout the range leaves, while the engine's layouts are flat. | Fixed. |

## Not measured or pending — fotografía de la auditoría inicial

Esta lista conserva los límites registrados antes de las actualizaciones fechadas que siguen. Para el estado vigente de las áreas revisadas después, consulta las filas de cobertura de arriba y la última actualización al final del documento.

- **Randomized coverage of shared contexts, observers and reflection.** Dedicated macOS probes measured 23 matching context/observer lines and 14 matching reflection traces, but these combinations are not generated by the randomized fuzzer and the probes do not cover every interleaving.
- **Alcance de cancelación.** Los escenarios nativos de `ver40` son una referencia histórica, no una lista de trabajo pendiente del motor: las campañas diferenciales registradas para `CANCEL` tuvieron cero diferencias y la regresión de lectura cancelada por `IndirectAttribute` tiene prueba unitaria. No se afirma que cada fila de `ver40` se haya vuelto a ejecutar individualmente en la última ronda.
- **Full engine parity for the page table and edges.** The engine counts the room of edge vectors and keeps the native free list (#12), reuses the node of a recycled cache entry (#6) and places bodies and values with the native size of the attribute types (#18), but not the dedicated pages of requests over 0x100 bytes, the room of edges of indirect nodes, or a non-generic enum that keeps its tag in the spare bits of its payloads (#18). The measured cases match; this is not a claim that every allocation sequence does.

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
- **Windows.** Validation is deferred: no Windows build, runtime or parity campaign has been completed. All evidence on this page is from macOS arm64.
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

## Pendientes — corte del 2026-11-29 (histórico)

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

## Pendientes — corte del 2026-11-29 (histórico)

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

## Pendientes — corte del 2026-11-29 (histórico)

Siguiente: doble evaluación de una regla cancelada leída a través de un indirecto. Después: aristas/diferencia 12 y fase de reflexión. Las tres diferencias CACHED y las tres de ALL siguen abiertas. También siguen pendientes las fases completas de contextos compartidos/observadores y el supuesto no confirmado de flags conservados en subgrafos reciclados.

Evidencia: `tools/GraphContinuationProbe/Results/Block4-2026-11-29/`.

## Input comparison (`Attribute(value:)`) and the 4d4a7e8 campaign

Added on 2026-11-30 (not in the earlier rows above, which describe the state before this change).

- **Input comparison, measured on macOS 15.8.3.** A write to an input created with `Attribute(value:)` is compared by its bytes, not by `==`. Measured with a negative zero over `0.0` (recomputes natively), an `Array` with the same content (recomputes), a long `String` in another buffer (recomputes), a struct whose own `==` says equal (recomputes), and a class with a new instance and the same content (recomputes). The commit `4d4a7e8` makes the engine use `.bitwise` for this creation path. Details and evidence: `docs/AttributeGraph/HALLAZGOS-VALUES.md`, sections 12 to 19.
- **The same write through a shared handle** (`Graph(shared:)`) recomputes natively and, with `4d4a7e8`, in the engine.
- **Campaign on `4d4a7e8`** (one process per seed, 40 operations, 5000 seeds per range, native 15.8.3): DEFAULT, INDIRECT, RESUMABLE, CANCEL and ALL with 0 differences; CACHED only with the authorized seeds (`1164`, `203605`, `203892`); VALUES 161 of the 173 earlier differences now agree, but 33 seeds that agreed before now differ. These 33 are regressions open in `HALLAZGOS-VALUES.md`, section 22.
- **Not measured on macOS 15.8.3**: the policies `viewValue`, `stateWrite` and `environment` (measured on 15.7.9 in `DISENO-M2.md`); see `docs/AttributeGraph/PENDIENTE-COVERAGE-GPT.md`.

## Bloque A (`compareValues` `0x103` frío/caliente para POD) — 2026-12-01

- **Cambio aplicado:** `Sources/SwiftAttributeGraph/Comparison/CompareValues.swift` elimina la exclusión `!TypeLayout.isPOD(Value.self)` para que `compareValues(_:_:options:)` en modo 3 con `copyOnWrite` (`0x103`) consulte `ComparisonLayoutCache.shared.fetch` también para POD (1.ª llamada asíncrona → `bitwiseEqual`; 2.ª llamada caliente → `Equatable.==`; con `0x303` / `fetchLayoutsSynchronously` → `Equatable.==` desde la 1.ª llamada).
- **Línea base roja previa al cambio (`CompareValuesTests`, Debug):** `podComparisonFallsBackToBytesUntilLayoutIsReady` falló en la 1.ª llamada `0x103` (`true == false`).
- **Comandos ejecutados tras el cambio (macOS 15.8.3, `24H241`, arm64):**
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --filter CompareValuesTests`: **8/10 pasaron, 2 fallos** (`podComparisonFallsBackToBytesUntilLayoutIsReady` y `synchronousLayoutFetchSkipsTheColdByteFallbackForPOD` pasaron; fallaron 2 pruebas preexistentes que esperan `true` en la 1.ª llamada fría `0x103`: `copyOnWriteBitDecidesPODEqualityInModeThree` en `CompareValuesTests.swift:64` y `optionsSelectTheMode` en `CompareValuesTests.swift:69`).
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release --filter CompareValuesTests`: **8/10 pasaron, los mismos 2 fallos** (`CompareValuesTests.swift:64` y `:69`).
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --filter "ComparisonModeCasesTests|ComparisonOptionsTests|ComparisonResolutionTests|ComparisonEnumBytesTests|EdgePartialCompareTests|PartialCompareFastPathTests"`: **30/30 pasaron** en Debug y **30/30 pasaron** en Release (`-c release`).
- **Estado:** cerrado. Tras ajustar las 2 pruebas antiguas (`copyOnWriteBitDecidesPODEqualityInModeThree` y `optionsSelectTheMode`) para calentar el descriptor explícitamente con `0x303` antes de comprobar `0x103` caliente (sin eliminar aserciones ni modificar código de producción):
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --filter CompareValuesTests`: **10/10 pasaron** en Debug.
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release --filter CompareValuesTests`: **10/10 pasaron** en Release.
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --filter "ComparisonModeCasesTests|ComparisonOptionsTests|ComparisonResolutionTests|ComparisonEnumBytesTests|EdgePartialCompareTests|PartialCompareFastPathTests"`: **30/30 pasaron** en Debug y **30/30 pasaron** en Release (`-c release`).
  - `ComparisonLayoutCache` modela el fetch asíncrono de forma determinista (1.ª llamada `false`, siguientes `true`), sin no-determinismo entre repeticiones.
