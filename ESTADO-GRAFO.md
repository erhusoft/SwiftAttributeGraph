# Graph Engine Status (updated 2026-12-03)

The latest integrated code covered here is `a2737f2`, with the documentation update in `e22d21b`. The dated notes below record earlier revisions. See [COVERAGE.md](COVERAGE.md) and [§14 of the audit](AUDITORIA-INTEGRAL-PARIDAD-2026-12-02.md) for the verification record and remaining limits.

- `95717af` matches the deterministic first cold write for mode 3. The native background queue can extend the cold window, producing differences only in the evaluation counter in the recorded `VALUES` runs.
- `a2737f2` counts edge-vector space on pages (#12), reuses recycled cache nodes (#6), and uses native body and value sizes for the measured types (#18). It also integrates the measured comparison-cache keys, rule comparison modes and explicit prefetch. Three spare-bit enum layouts remain known issues.
- The recorded campaigns found zero differences in `CACHED` and `ALL`. The measured 80-operation `DEFAULT` seeds 4863 and 6786 also match. The final audit records 1107 Debug tests and 1106 Release tests with no failures and five known issues. The last fuzzer run predates explicit prefetch and does not invoke it.

## Historical GPT update — `Attribute(value:)` comparison policy, 2026-12-01

- **Merged branch:** work from `gpt/continuacion` was fast-forwarded to `master`. The latest engine commit is `8269a28` (`fix(compare): match native cold-to-warm value comparison`); `master` is 11 commits ahead of `origin/master`. Nothing was pushed.
- **Policy at this revision:** `Attribute(value:)` uses `.equatableAlways`, matching native `External<T>` mode `0x103`. The engine does not yet reproduce the native asynchronous transition from byte comparison while cold to `Equatable.==` once the descriptor is ready.
- **Regression test:** `AppleCreationAPITests.aValueAttributeUsesEquatableAlwaysForWrites` verifies that writing `-0.0` over `0.0` leaves the version and stored value unchanged. It failed before the change and passed afterward.
- **Tests on the updated checkout:** focused `AppleCreationAPITests`, `EquatableAlwaysTests`, and `CompareValuesTests` passed **26/26 in Debug and Release**. The full suite passed **900/900 in Debug**. The full Release suite hit two timing thresholds under load; isolated reruns of `IndirectRedirectPerformanceTests`, `MultiThreadContextPerformanceTests`, and `HotReadPerformanceTests` passed **4/4**.
- **`VALUES` fuzzer (evidence from a temporary copy with the same change; not rebuilt from this checkout):** across 10,000 cases there were **0 differences** from native with `AG_ASYNC_LAYOUTS=0` in Debug and Release. Against native with normal asynchronous behavior (`FUZZ_COUNT=1`), there were **177 differences per configuration**, all counter-only (`ec-only`); there were no value, structure, or termination differences. The differing seed IDs were not recorded in the summary, so the table must be regenerated and saved from `master`.
- **Phases to rerun after the change:** the latest recorded `CACHED` result had 3 differences (`1164`, `203605`, `203892`), and `ALL` had 3 (`1447`, `3904`, `202162`). These predate `.equatableAlways` and are not current results. Rerun `VALUES`, `CACHED`, and `ALL` from `master`, preserve the seed lists, and distinguish counter-only differences.
- **Values report:** detailed investigation and the temporary experiment are in [HALLAZGOS-VALUES.md](HALLAZGOS-VALUES.md).

Earlier updates document superseded states and are retained as history.

## GPT update — indirect attributes, reflection, and callbacks, 2026-11-29

- Closed the double evaluation when reading a cancelled rule through `IndirectAttribute`: native and engine run the rule twice in total and leave `valueState=89`. Implementation: `07ec88e`; regression test: `de1bb7b`. Subsequent full suites: **894 Debug / 893 Release**, zero failures (Release without parallel execution).
- Compared scenarios `ver11d`, `ver12d`, `ver13b6/b7`, and `cov79-e-metadata-for-each-field` against the native binary: 14 identical traces. Coverage probe 79 now also calls `Metadata.forEachField` in the engine.
- Compared shared-context and observer scenarios: 23 identical lines, including writes to observed sources and callbacks between contexts. Details: [CONTINUACION-GPT-BLOQUE5-CONTEXTOS-OBSERVADORES.md](CONTINUACION-GPT-BLOQUE5-CONTEXTOS-OBSERVADORES.md).
- `ver26` (scope decision closed): the native page-and-edge allocator (`alloc_bytes_recycle` with exact `size == block_size`, in-place `realloc_bytes`, `alloc_slow`, and `vpos="post"`) is verified in `tools/NativeProbe/SimuladorAristas/sim.py` (`984/984` historical matrix cases, `5/5` in `IndependentEdgeMatrix`, and `3/3` in `NovelEdgeMatrixV2`/`V3`). It will not be ported to the engine: `SwiftAttributeGraph` keeps separate edge arrays and `AttributeID.rawValue` as `generation + slot`, accepting the observable `Graph.forEach` order difference and the functional `CACHED` collision (`1164` and `203892`). We do not add `generation` to `SubgraphNodeCache.Key` because native correctly hits when reusing the same offset (`536 → 536`). Details: [AJUSTE-ESPACIO-ARISTAS.md](AJUSTE-ESPACIO-ARISTAS.md).
- **`CACHED` and `ALL` audit** (40 operations, Debug and Release, `new_regressions: []` against `6633494`):
  - `CACHED` (3): `1164` and `203892` (slot collision caused by `ver26` offsets), and `203605` (`forEach` page order).
  - `ALL` (3): `1447` (`op 35`), `3904` (`op 31`), and `202162` (`op 32`). All are the known #14 `VALUES` difference (cold/warm window, only the `ec` counter differs: native `2` vs engine `1`, same `out=3`).
- **Temporary offset experiment:** `/private/tmp/ag-offset-prototype` modeled virtual edge reservations without changing the actual arrays. In that prototype, traces and IDs for `1164` and `203892` match native in Debug and Release; same-offset/different-offset controls also preserve native results. The `CACHED` campaign had no differences; `ALL` retains the three counter differences above. The prototype is not integrated and is not engine coverage; it does not change the residuals listed here. Offset matrices scored 447/449 in Debug and Release (two `ver33` cases still differ); the separate native simulator scored 984/984 in measured matrices, 5/5 in the independent matrix, and 3/3 in `NovelEdgeMatrixV2`/`V3`. See [AJUSTE-ESPACIO-ARISTAS.md](AJUSTE-ESPACIO-ARISTAS.md) for the simulator's scope.

Reflection was verified only on macOS arm64. **Windows is deferred**: no Windows build, runtime, or parity campaign is available for this work. No next engine change is selected here; functional residuals `1164` and `203892` depend on the accepted offset difference and were only corrected in the temporary experiment.

## GPT update — block 4, 2026-11-29

Closed the measured states **25/8/89**, including the difference between mutating and explicitly invalidating rules that are already dirty. **893 Debug / 892 Release**, zero failures; **150 native observations**; **160,000 pairs**, no new regressions against `1e85d63`. `CACHED` decreased from **8 to 3** differences, and `ALL` from **5 to 3**. Performance stayed within the +10% limit.

Next: cancelled indirect attributes; edges/difference #12; reflection. Report and limits: [CONTINUACION-GPT-BLOQUE4.md](CONTINUACION-GPT-BLOQUE4.md). Earlier updates are retained as history.

## GPT update — block 3, 2026-11-29

Closed C1: cache sweep after matching `forEach` and member cleanup when recycling nodes. **888 Debug / 887 Release**, zero failures; **126 native observations** and **160,000 differential pairs**, no new regressions against `8755b54`. `CACHED` decreased from **13 to 8** differences. Performance stayed within +10%.

Next: valueState 25/8/89; cancelled indirect attributes; edges/difference #12; reflection. Report and limits: [CONTINUACION-GPT-BLOQUE3.md](CONTINUACION-GPT-BLOQUE3.md). Earlier updates are retained as history.

## GPT update — block 2, 2026-11-29

Closed the measured `Subgraph.update` rule: per-subgraph flag selection, clearing before evaluation, and propagation when linking dirty children. Suite: **887 Debug / 886 Release**, zero failures. Oracle **96/96**; fuzzer **160,000 pairs**, no new regressions against `0c7b23d`. Performance stayed within the +10% limit.

Next: C1 sweep; valueState 25/8/89; cancelled indirect attributes; edges/difference #12; reflection. Details and limits: [CONTINUACION-GPT-BLOQUE2.md](CONTINUACION-GPT-BLOQUE2.md). Earlier sections are retained as history.

## GPT update — 2026-11-28

Fixed counters and requests for shared contexts, draining `onUpdate` when entering `Subgraph.update`, and offset counts. Tests were red before implementation; sources and tests were frozen and hash-checked during the campaign.

- Debug **883** and Release without parallel execution **882**, zero failures; depth tests included.
- Dedicated oracle **48/48 pairs**; matrices A/B/C **192/192, 80/80, 135/135**; ver24 **25/25**, ver25 **129/129**, ver26 **33/49** (its 16 differences remain open), ver33 **40/40 valid lines**.
- Fuzzer: **140,000 pairs up to 40 operations** and **20,000 up to 80**. Unflagged, INDIRECT, RESUMABLE, and CANCEL had zero differences in both ranges and configurations. CACHED retained 13 seeds. VALUES and ALL showed a cold window when using one process per seed; the **414 observed differences** produced exactly the same traces with `0992676`: **0 new regressions**. At 80 operations, only seeds 4863 and 6786 differed in Debug and Release.
- Subgraph creation/release: **9.44 → 9.20 ms** and **18.39 → 18.08 ms**, medians of three against `0992676`; both meet the +10% limit. No optimization pass was run.

The claim that `_dirty_flags` survives node recycling was not confirmed: new probes create clean subgraphs and the native constructor clears the field. The engine is not changed without that scenario. The per-subgraph rule remains open: `ver42:G2` reproduces cancellation differences `3a` and `3b`.

**Next work, in order:** per-subgraph `Subgraph.update` rule; C1 cache sweep; valueState 25/8/89; double evaluation through an indirect attribute; edges/difference #12; reflection. The assumed pool definition and shared-context/observer phases also remain open.

Full report: [CONTINUACION-GPT-BLOQUE1.md](CONTINUACION-GPT-BLOQUE1.md). Probe sources are in `tools/GraphContinuationProbe/`.

## Earlier history (keep for reference)

The entries below record earlier states before `0992676`; their pending lists do not replace the current header.

## Closed and verified by Gemini (commit `0e2d8ff`)

Unflagged fuzzer: 0 differences in 140,000 sequences (40 operations); at 80 operations only seeds 4863 and 6786 differed (#12). Extension phases over 5,000 seeds: `INDIRECT` 0, `CANCEL` 0, `RESUMABLE` 0, `VALUES` 1 (cold vs warm, accepted), `CACHED` 6, `ALL` 4. Matrices A/B/C: 192, 80, 135; ver24 25, ver25 129/129, ver26 33/49, ver33 40/40.

## Implemented but not verified by Gemini (commit `d36b009`)

Cancellation matches native: a cancelled rule runs again only if an input had changed at the start; a popped cancelled frame retains its bits (`valueState` 89); its returned value is stored and its version advances; `Subgraph.update` updates each node once. Local comparison against the native binary: CANCEL 0/2,500, INDIRECT 0/1,500, unflagged 0/10,000, all phases together 1/1,500 (seed 1447). `ver39`: 34/36 lines identical on both sides.

Gemini prompt: `plan/gemini/PROMPT-RONDA-VERIFICACION-d36b009.md`.

## Pending at that point, in order

1. Audit Gemini's report on `d36b009`.
2. Remaining CACHED and ALL cases (about 10 seeds per 10,000): valueState 25 or 89 after `addInput` and `mutateBody` with a dead source (seeds 3362, 4057, 201456, 203523, 4787, 1740); cache entry eviction (893, 1164, 2675, 202580, 204017); and an evaluation counter (202210).
3. New fuzzer phases: shared contexts (`Graph(shared:)`), attribute and subgraph observers (including a write to an observed source), and a reflection matrix (`Metadata.forEachField`).
4. Edges and difference #12: exact data in `ver38` (`/private/tmp/gemini-oraculo-huecos-api/results-ver38/`) and simulator `tools/NativeProbe/SimuladorAristas`.
5. Optimization: subgraph creation and release are +26% and +32% against `873b0d2` (10% limit). Then repeat performance numbers and put them in a separate document (`README` no longer carries them).

## Working method (to avoid repeating mistakes)

- First inspect the decompiled C pseudocode (`tools/parity-AttributeGraph/AttributeGraph-decompiled`), then Gemini's measurements. Do not accept Gemini's explanations without checking; its numbers are useful when accompanied by hashes, `diff -rq` of `Sources` and `Tests`, and md5.
- Use Gemini Carbon at `medium` or higher; Hydrogen is not sufficient.
- Compare locally against native: binary `/private/tmp/gemini-fuzzer-grafo/scratch/native-debug` and a copy of the probe linked to the engine (recreate with `GRAPH_FUZZ=1 FUZZ_FIRST=… FUZZ_COUNT=1 FUZZ_<PHASE>=1`).
- Tests first (red with native's measured result), then the fix, then the full suite.
- A node is named by its position in a page table (`NativeOffsetTests`); a write is compared by bytes while cold and by `==` while warm, and the engine models the latter.
- Push only when the owner asks.

## Update: Gemini verified `d36b009` (report on `fc39a9e`, Carbon medium)

Integrity was checked (`diff -rq` matched; Gemini's pasted `Tests` md5 was corrupted, so the diff is authoritative). Unflagged: 0/140,000; 80 operations: seeds 4863 and 6786. INDIRECT, CANCEL, RESUMABLE: 0 and 0. CACHED: 6 and 5; ALL: 4 and 0 (same seeds, no new ones). VALUES had 0 in a continuous run: seeds 500, 501, 4523, 4546, 4547, 200014, and 203506 appeared only in the cold window at process start (cold vs warm, accepted). Matrices and ver24–ver33 matched the baseline. `ver39`: 39/39 lines identical between native and engine, including `setSource` to a dead attribute (both abort) and a write to an observed source in the same context.

### New findings for the next session, in order

1. **Real engine issue with shared contexts:** `Subgraph(graph: g2)` with `g2 = Graph(shared: g1)` aborts with `makeSubgraph: the parent subgraph was invalidated` (`Graph.swift` around 222): `g2.makeSubgraph()` checks the shared handle's empty subgraph table instead of the underlying graph's `storageGraph.subgraphs`. Native returns `indTop=[g1:[],g2:[]]|cv0=16|consTop=[g1:[],g2:["src"]]|cv1=17|rEc=2`. Also, `IndirectAttribute.source` is `mutating` in the engine but `nonmutating` natively. This was the first block 3 task.
2. **`valueState` 25 or 8 or 89 vs 9 or 9 or 88** (seeds 1740, 4057, 201456, 203523, 4787, 3362): an input dirtied after a rule adds an edge with `addInput` gets 25 (= dirty|valueExists|0x10), while the engine gets 9; if the source is already dirty when `mutateBody(inv=1)` runs, native does not propagate dirty again (8), but the engine does (9); and seed 3362, where a rule reads `[a4, a5]` and `a4` invalidates `a5`'s subgraph during the update, gives 89 vs engine 88. Inspect `add_input` and `mutate_body` in C.
3. **Native evicts the cache earlier** (893, 1164, 2675, 202580, 204017), plus evaluation counter seed 202210.
4. **`ver40` (native only; not yet ported to the engine):** a stateful rule sees an input as changed on the rerun after cancellation; a cancelled rule with no prior value or assignment aborts; `invalidateValue()` leaves valueState 219 and 217 after cancellation; a newly read edge survives a cancelled run (and no old edges are pruned); with two chained cancelled rules, the inner one runs and the outer frame is popped without running; with `Subgraph.update` and several flags, the subgraph dirty flag is cleared while rules remain at 89, and a cancelled node may run twice if visited by a parent. Port these scenarios to the engine (the local `scratchpad/fz2` probe can run them) and compare line by line.

## Update: Gemini block 2 (report on `b65f8af`, Carbon medium; engine at `d36b009`)

Integrity was checked (`diff -rq` matched). Findings, reliability, and caveats:

- **`ver40` native vs engine: 27/30 identical lines** (all stateful cancellation, edges, and two chained rules). The three differences are in `5d`:
  1. `Subgraph.update(flags:)`: native returns early when `(subgraph dirtyFlags & flags) == 0`; after `update(2)` and `update(5)`, flags are clean, so `update(7)` does not scan even though rules remain at 89. The engine still scans (see `Graph.update(_:flags:)`).
  2. Reading a cancelled rule through `IndirectAttribute` evaluates it twice in one read in the engine (`rEc` +2). This is a real issue in the indirect read path.
- **`valueState` rules reported by Gemini** (must be confirmed in C `propagate_dirty`/`mutate`): an input dirtied after a rule adds an edge with `addInput` gets dirty and 0x10 (25); if the source is an input it gets only dirty (9); `mutateBody(inv:true)` propagates dirty to readers only if the rule was not already dirty (8); a producer whose value does not change on reevaluation does not clear its consumers' dirty bits (89 until someone reads them, seed 3362). **Gemini correctly identified 0x10 as `mainThread` this time.**
- **Cache (C1, explains 893, 2675, 202580, 204017, 202210):** a `cachedValue` entry with no consumers (`outputs.isEmpty`) is swept on the next `cachedValue` miss in the subgraph if there was a preceding `Subgraph.forEach(flags)` with `(subtreeFlags & flags) != 0`, a `Subgraph.update(flags:)`, or any subgraph invalidation; a hit does not sweep. `cachedValue` options do not change this.
- **Cache (C2, explains 1164):** the first `cachedValue` in a subgraph reserves page space for the cache structure (amount not measured: in 203523, `a2=640` and the next node is `1148`); the engine does not account for it, so IDs shift.
- **`E` (native only):** creating without a current subgraph aborts with `attempting to create attribute with no subgraph: External<Int>` (the engine already aborts with the same message). `intersects`, `isDirty`, and `update(flags:)` do NOT enforce `forEach`'s context rule (engine: unchecked). The five `AGCachedValueOptions` bits change nothing (engine ignores them). The main-thread handler runs on the thread reading a rule, not when writing an input. `Attribute(type:)`: byte-to-`==` transition depends on background layout construction time (confirms difference #14).
- **Gemini claims not accepted:** its cause for `ver40 5d` lines 29/30 (“the indirect path invokes the update again”) is only a hypothesis; for 1164, it claims IDs differ without measuring cache space.

### Next-session order

(1) double evaluation through an indirect attribute; (2) `Subgraph.update` early return (check with the local fuzzer); (3) cache sweep C1; (4) inspect C rules for `valueState` before `propagate_dirty` and body mutation; (5) cache page space C2.

### Failed attempt (not in the repository)

An early return in `Subgraph.update(flags:)` when `(dirtyOwnFlags | dirtyDescendantFlags) & flags == 0` made the `ver40 5d` test pass, but local comparison against native produced **10 differences** in unflagged seeds 0–4999 (previously 0), so it was reverted (regression rule 3). Native's condition is more involved: inspect C `Subgraph::update` (`18a87fffc`) to determine which flags it checks (the subgraph's or each child's, and when they are cleared) before trying again.
