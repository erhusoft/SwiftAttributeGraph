# Findings: `VALUES` differences (`Double`) vs. native

This report preserves the original investigation and follow-up experiments. The deterministic first cold write was integrated in `95717af`. The native asynchronous publication window still produces counter-only differences. For the latest evidence on input writes and the comparison changes in `a2737f2`, see [§§11, 13 and 14 of the audit](AUDITORIA-INTEGRAL-PARIDAD-2026-12-02.md).

## 1. Classification of the 173 differing VALUES seeds

Method: one process per seed, 40 operations, Debug, ranges 0–4999 and 200000–204999 (`results-valall`).

- **75 have a prior zero write** (`val_wr` of `0.0` or `-0.0` before the first difference); 72 of them use `-0.0`.
- **98 have no visible zero write**. All start with a `val_rd` of a newly created `Double`, preceded by `val_new` and `ns`.
- In all 173 cases, the difference is **only in the `ec=` counter**: no observed value changes (classification script).

## 2. Source of the initial zero

In `tools/GraphContinuationProbe/Sources/Probe/GraphFuzzerExt.swift` (line 364), every generated `Double` is created with `Attribute(value: 0.0)`. Therefore, the initial zero is present in all 173 seeds even when the trace does not show it as a write.

## 3. Experiments (on the 173 seeds; not integrated)

| Variant | Match native | Notes |
|---|---:|---|
| Store `-0.0` over `0.0` (sign-bit-only zero) | 66 | Breaks 7 tests: 12 issues, all related to comparison policy (`ComparisonPolicyTests`, etc.). |
| Store every equal write | 154 | Breaks the default policy (R8, R9). Upper bound for this hypothesis. |
| Discard `-0.0` when equal | 0 | Worse: native does store `-0.0`. |
| Compare `Double` bitwise | 66 | Same result as changing only the sign bit. The 98 without zero are unchanged. |

None of the write variants resolves the 98 cases without zero.

## 4. Decompiled C analysis (macOS 15.8.3)

- `AG::Graph::value_set` → `value_set_internal`: when the type matches and a layout is available, it calls `LayoutDescriptor::compare`; if `LayoutDescriptor::fetch` returns `1` (no layout), it compares with a null layout pointer.
- `LayoutDescriptor::compare` (`misc/18a8794bc_compare.c`): without a layout it compares **bytes** in 8-byte chunks; with a layout it calls `Compare::operator()`.
- `LayoutDescriptor::Builder::should_visit_fields` (`misc/18a87cf84_should_visit_fields.c`, around line 18): if `TypeDescriptorCache::fetch` returns `1` for the type, it adds an `add_field` (`DataItem`, a **byte** block) and does not visit fields. `Double` takes this path, so it is compared bytewise even when the layout is ready.

Consequence: native compares a `Double` input created with `Attribute(value:)` by bytes. The engine compares it with `==`.

## 5. Minimal scenarios (native and engine, three repetitions where applicable)

- **`-x` rule with a `0.0` input:** both produce `-0.0`. Writing `0.0` again: neither changes.
- **Write `-0.0` over `0.0` (new input):** native stores `-0.0`; the engine stores `0.0`. The rule returns `0.0` natively (it reevaluates) and `-0.0` in the engine (stale result).
- **`1.0` → `0.0` → `-0.0`** (type has already been written): native stores `-0.0` and reevaluates; the engine does not. **The difference also occurs when warm.** This contradicts the earlier `DISENO-M2.md` conclusion (warm = `==`) for `Attribute(value:)` inputs; `@State` is a separate path and was not tested here.
- **Rule reads a `0.0` input, then it is written to `1.0`:** both evaluate equally (counter 1 → 2).
- **Rule reads a `0.0` input twice:** both evaluate once.

## 6. Open questions

- **The 98 seeds without zero:** the minimal counter-rule scenario does not reproduce them. Their pattern includes an `ns` (namespace or subgraph change) before the differing `val_rd`. Next test: create the rule in one subgraph and read it from another context.
- **The 9 seeds with zero** that still differ under bitwise comparison.
- **Owner decision:** whether `Double` input comparison should switch to bits (the native path), and what happens for `@State` (`DISENO-M2.md`, option A).

## 7. Tools (temporary, now deleted)

- Temporary `gpt/continuacion` worktrees for each experiment; all were deleted. The main repository was unchanged except for `COVERAGE.md` (from another session).
- Minimal scratchpad scenarios (`zero-scn`, `rule-scn`, `count-scn`): native probes built with the same `build.py` command, and the engine probe built from a package pointing at `AttributeGraph`.

## 8. Test: input and rule in different subgraphs

Scenario: a `Double` input in one subgraph, an `x*2` rule in another, read, write `1.0`, read, then read again.
Native and engine match exactly: `0.0` (1 evaluation); `2.0` (2 evaluations after the write); the second read is unchanged.
Conclusion: changing subgraphs does **not** reproduce the counter difference in the 98 seeds.

## 9. Test: subgraph update between reads

Scenario: input and rule in the same subgraph; read; call the subgraph's `update(flags: .all)`; write `1.0`; read; read again.
Native and engine match exactly (`0.0`/1; `2.0`/2; second read unchanged).
Conclusion: subgraph update **does not** reproduce the counter difference. The `up` operation appears in 91 of the 98 seeds, but is not sufficient by itself.

## 10. Correction: the 98 seeds without zero are not all Doubles

Trace review (`results-valall`): the 98 seeds without a zero write **are not all `Double`**. Most created values are `arr`, which the generator creates as `Attribute(value: [1, 2])` (`GraphFuzzerExt.swift`, line 385); `pair`, `opt`, `enm`, and `str` also occur.

The earlier classification (98 without zero = “read of a newly created Double”) was incorrect. This group is actually arrays and possibly other non-scalar types.

## 11. Test idea

In native, comparison depends on the type: `Double` (a scalar) is compared by bytes (section 4). For `Array`, `==` compares elements, while byte comparison checks the internal representation (the buffer reference). Two arrays with the same contents can have different bytes.

Hypothesis: native compares `Array` by bytes and the engine uses `==`, so writing an equal array counts as a change natively but not in the engine.

Proposed minimal test: create `Attribute(value: [1, 2])`, write another `[1, 2]`, read a dependent, and count evaluations on both sides.

## 12. Result: writing an equal Array

Minimal scenario: `Attribute(value: [1, 2])`, a dependent that counts evaluations, a write of another `[1, 2]`, then a second read.
- **Native:** the equal write reevaluates the dependent (evaluations 1 → 2).
- **Engine:** it does not reevaluate (evaluations 1 → 1).

This confirms section 11's hypothesis: native compares `Array` by bytes (its representation), while the engine uses `==`. This is a different policy difference from `Double` and explains the 98 non-scalar seeds.

## 13. How native selects the comparison mode

- `AG::LayoutDescriptor::_AGOverrideComparisonForTypeDescriptor` (`tools/parity-AttributeGraph/AttributeGraph-decompiled/core_api/18a897ed8__AGOverrideComparisonForTypeDescriptor.c`): a per-type-descriptor **override** table. This is the explicit API path, not the default mode.
- Default mode: the low two bits of the type flags (`AGAttributeTypeFlags`). `0` means bitwise (bytes). Documented in `AttributeGraph/Sources/SwiftAttributeGraph/Rule/AttributeTypeFlags.swift`.
- Inference: an `Array` without an override uses the default bitwise mode, consistent with section 12. **Not verified:** the type metadata constructor sets the exact `Array` bits; that code was not inspected.

## 14. Result: compare every input write by bytes

Experiment (temporary worktree, not integrated): replace `type.isEqual` with `bitwiseEqual` (bytes) in `NodeBox.store` for all types. On the 173 differing VALUES seeds:

| Group | Matches native | Differs |
|---|---:|---:|
| Con escritura de cero previa | 73 | 2 |
| Sin escritura de cero | 96 | 2 |

Total: **169/173**. This includes the array group (section 12) and signed-zero group (sections 3 and 14).

This supports the conclusion that native compares `Attribute(value:)` inputs by bytes for every type, while the engine uses `==`. Before accepting it, the following remained:
- Full test suite (tests that assert `==` policy were expected to fail).
- Performance gate (byte comparison on every write).
- `@State` path (`DISENO-M2.md`), not tested here.
- The 4 seeds that still differ.

## 15. Types tested against native (equal-value write through `Attribute(value:)`)

| Type | Native | Engine |
|---|---|---|
| Short `String` | unchanged | unchanged |
| Long `String` (40), different buffer, same contents | **reevaluates** | unchanged |
| `Int` | unchanged | unchanged |
| `Equatable` struct | unchanged | unchanged |
| Trivial struct | unchanged | unchanged |
| Class, new instance with same contents | **reevaluates** | **reevaluates** |
| Struct with custom `==` (13 equals 3) | **reevaluates** | unchanged |
| `Array` with same contents | **reevaluates** | unchanged |
| `Double` `0.0` → `-0.0` | **reevaluates** | unchanged |

Conclusion: native compares inputs by bytes for every tested type, while the engine uses `==`. No difference is visible for types without a buffer or custom `==` when both policies produce the same result.

Open: the `@State` path (`DISENO-M2.md`) was not tested here.

## 16. Follow-up work

Remaining tests, in order:

1. **`@State` path** (`DISENO-M2.md`): write an equal value to `@State` inside a real view, using the `SwiftUIPairTests` harness against native. Determine whether it uses `==` (as measured) or bytes (as `Attribute(value:)` does). This determines whether byte comparison can be global or limited to `Attribute(value:)`.
2. **Environment path** (`ValuePolicy.environment`): perform the same check.
3. **The 4 VALUES seeds** that still differ under byte comparison (2 with zero, 2 without): identify the cause.
4. **The test suite:** 103 byte-comparison issues are tests that assert `==`. Use native measurements for each path to decide which expectations should change and which should remain.
5. **Performance:** measure the cost of byte comparison on every write against the 152 ms gate.
6. **Owner decision:** final policy for each write path.

## 17. What we likely misinterpreted (engine conditions)

- `Attribute(value:)` creates an input with `.comparison(.equatableAlways)` (`AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`, line 26). That policy was measured on **macOS 15.7.9** using the `compareValues` function, **not** by writing to an input.
- Our measurement (15.8.3, write to an input created with `Attribute(value:)`) showed **byte comparison** for all tested types. The input policy had been inferred from another function and another OS version.
- Other conditions that affect comparison:
  - Default `makeInput`: `.viewValue` (field-based; `==` for `Equatable`, bytes for trivial types). Different from `Attribute(value:)`.
  - Offset attributes: `isEqual: ==` (`Attribute/Graph+OffsetAttribute.swift`).
  - Partial edges: `edgeComparators` (`Update/Graph+EdgePartialCompare.swift`).
- Still to confirm: the exact mode/options native assigns when creating an input with `Attribute(value:)` on 15.8.3, instead of inferring it from `compareValues`.

## 18. Behavioral confirmation (independent of the C analysis)

Cases measured against native (15.8.3), writing to an input created with `Attribute(value:)`:
- Struct with custom `==` (`13` equals `3`): reevaluates. Rules out `equatableAlways` (which would use that `==`).
- `Double` `0.0` → `-0.0`: reevaluates. Rules out `equatableAlways` (which would use `==`).
- `Array` and long `String` with the same contents: reevaluate. Rules out `equatableUnlessPOD` (which would use `==` for non-trivial types).

Only `bitwise` matches all cases. Conclusion: native uses byte comparison for inputs created with `Attribute(value:)`, while the engine uses `equatableAlways`. Behaviorally confirmed. Still open: run the suite with this change and decide what to do with tests that assert `equatableAlways`.

## 19. Candidate fix: bitwise comparison for `Attribute(value:)`

One-line change in `AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`: use `graph.makeInput(value, comparison: .comparison(.bitwise))` instead of `.equatableAlways`.

Results (temporary worktrees, not integrated):
- **Full suite (Debug):** 895/895, no issues.
- **VALUES (173 differing seeds):** 169 match native; 4 differ.
- **Byte comparison for all writes** (section 14): 169/173, but caused 103 suite issues. The scoped fix achieves the same result without breaking tests.

Open before integration:
- Performance gate (152 ms) with this change.
- `@State` and environment paths are unchanged by this fix.
- The 4 seeds that still differ.
- Owner decision.

## 20. VALUES seeds still differing with the `Attribute(value:)` fix

With the fix (`bitwise` in `Attribute(value:)`), 4 of the 173 still differ. The observed value matches in every case; only the `ec=` counter changes:

| Semilla | Divergencia | Nativo | Motor corregido | Operación previa |
|---|---|---:|---:|---|
| 1234 | `val_rd:v0` (paso 38) | ec=2 | ec=3 | `val_rd:v2` (paso 37) |
| 3067 | `val_rd:v2` (paso 39) | ec=1 | ec=2 | `nsr:a8` (paso 38) |
| 203700 | `val_rd:v1` (paso 26) | ec=1 | ec=2 | `ni:a1=15` (paso 25) |
| 204757 | `val_rd:v0` (paso 25) | ec=2 | ec=3 | `val_new:v3(enm)` (paso 24) |

In all four cases the engine evaluates one extra time, following different preceding operations; this does not appear to have a single cause. Each case still needs review using the full trace and rule context.

## 21. Performance gate with the `Attribute(value:)` fix

Release, `HotReadPerformanceTests`, temporary worktree with `Attribute(value:)` using `bitwise`:
- Lectura de input: 141,0 ms (10 M lecturas).
- Lectura de regla: 143,6 ms (10 M lecturas).
- Límite de la compuerta: 152,25 ms (145 + 5 %). **Pasa.**

The change affects input creation only, not hot reads. Still pending at that time: integrate it and update the comments in `Attribute+AppleCreation.swift` and `External.swift` (see `PENDIENTE-COVERAGE-GPT.md`).

## 22. Full campaign at commit 4d4a7e8 (`bitwise` in `Attribute(value:)`)

One process per seed, 40 operations, 5,000 seeds per range, compared with native 15.8.3.

| Fase | Rango 0–4999 | Rango 200000–204999 |
|---|---|---|
| DEFAULT, INDIRECT, RESUMABLE, CANCEL, ALL | 0 | 0 |
| CACHED | `1164` | `203605`, `203892` (autorizadas) |
| VALUES | 28 | 17 |

In VALUES, **161** of the 173 seeds that differed in the original engine now match. However, **33 new seeds** now differ despite matching before: `53, 136, 237, 264, 1306, 1390, 1548, 2062, 2231, 2359, 2846, 3016, 3454, 3619, 3866, 4070, 4447, 4469, 4824, 4840, 200168, 200761, 201840, 202368, 202386, 203037, 203189, 203323, 203561, 203739, 203796, 203965` (plus `1164`, which belongs to CACHED).

These 33 are **regressions** compared with the previous engine. The most likely cause is the switch to bitwise comparison in `Attribute(value:)`, because the earlier test covered only the 173 seeds that differed, not the others. Still pending: inspect the first divergence in one or two new seeds and decide whether to narrow the change (for example, to measured cases only) before publishing anything.

## 23. First divergences in new seeds after 4d4a7e8

The native and engine fixtures were rebuilt from commit `4d4a7e8` on macOS 15.8.3 (24H241), arm64, and isolated seeds were compared with `compare.py` (40 operations, one process per side). Logs are under `/private/tmp/ag-values-investigation-{debug,release}/results/`.

| Semilla | Configuración | Primera línea distinta | Clasificación |
|---|---|---|---|
| 53 | Debug and Release | Operation 21, native `val_rd:v1(out=0,ec=1)` vs engine `ec=2`; value matches. Input `v1` is `Double`; operations 12 and 20 write `-0.0` and `0.0`. | Counter only: the engine reevaluates the rule when operation 21 reads it. |
| 136 | Debug | Operation 22, native `val_rd:v0(out=3,ec=1)` vs engine `ec=2`; value matches. `v0` is an `Array`; `n0` was written, then `n2`, and operation 15 writes `n2` again. | Counter only: extra evaluation on operation 22's read. The difference did not reproduce in Release. |
| 237 | Debug and Release | Operation 29, native `val_rd:v0(out=0,ec=1)` vs engine `ec=2`; value matches. `v0` is `Double`; it is written as `-0.0` at op 23 and `0.0` at op 30. | Counter only: extra evaluation observed on read 29, before operation 30's write. |

**Cause established at the change level:** a temporary copy of parent `4d4a7e8^` was built, and the same seeds were rerun against the same native fixture. The parent uses `equatableAlways` for `Attribute(value:)` and matches native for 53, 136, and 237 in Debug and Release. Candidate `4d4a7e8`, which changes that policy to `bitwise`, reproduces the Debug differences in all three; in Release it reproduces 53 and 237, while 136 matches. Since the candidate commit changes only `Attribute+AppleCreation.swift`, the `bitwise` change causes this set of regressions in these traces; they are not an independent difference elsewhere in the engine.

The first divergences remain exclusively in `ec=`: operation 21 for seed 53, operation 22 for 136, and operation 29 for 237; observed values match. Relevant preceding writes are `v1=0.0` at op 20 for seed 53, `v0=n2` at op 15 for 136, and `v0=-0.0` at op 23 for 237. The evidence does not include a byte-by-byte dump of buffers at each write. The commit control therefore identifies the causal policy, but does not establish which individual byte or internal decision causes each extra evaluation. The Debug/Release difference for 136 is reproduced by the control: the parent matches in both; the candidate differs only in Debug.

**Scoped proposal, not implemented:** do not revert globally to `equatableAlways`, since that would also undo the 161 fixes. Keep `bitwise` only where native behavior was measured and confirmed, and retain the prior policy on paths/types without evidence. Before choosing type-based dispatch, classify the 161 matches and 33 regressions by type and causal write, then run both sets against each candidate. This is an experiment proposal, not a proven guarantee: because the regressions include `Double` (whose byte-based behavior was confirmed in the minimal probe), it may be necessary to keep bitwise comparison and fix downstream invalidation/extra evaluation in those sequences. No selective policy has yet been shown to preserve the 161 matches while eliminating the 33 regressions.

**Comandos ejecutados:**
- `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-investigation-debug --configuration debug` — compiló binarios nativo y motor; metadatos identifican engine HEAD `4d4a7e8`, macOS 15.8.3, build 24H241.
- `python3 tools/GraphContinuationProbe/compare.py ... --phases VALUES --starts 53 136 237 --count 1 --workers 1` — Debug reprodujo las tres divergencias.
- `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-investigation-release --configuration release` — compiló ambos binarios desde `4d4a7e8`.
- El mismo `compare.py` en Release — divergieron 53 y 237; 136 coincidió.
- Control causal temporal: `git archive 4d4a7e8^` en `/private/tmp/ag-values-parent-control/AttributeGraph`, copia del fixture `GraphContinuationProbe`, y `build.py --configuration debug` y `--configuration release`; `compare.py` contra el mismo binario nativo para VALUES 53, 136 y 237. El padre coincidió en las tres semillas en ambas configuraciones; el candidato presentó el patrón descrito arriba.
- `git show 4d4a7e8^:Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift` — confirma que el constructor anterior usaba `.equatableAlways`; inspección de `compare.py --help` confirma que este script no tiene opción `--baseline`.

No se modificó código ni se añadió prueba; las divergencias observadas son solo de `ec=`, no de valor. El control del padre se compiló en una copia bajo `/private/tmp`; no se alteró la rama de trabajo.

## 24. Measuring SwiftUI comparison policies on macOS 15.8.3

Discriminating cases from the `tools/parity-AttributeGraph/Compare` harness were rerun using real SwiftUI on macOS **15.8.3 (24H241), arm64**, with three executions per site in the same process. The `body` executions of a child view, an environment reader, and the view containing `@State` were counted. Results are cold/warm/warm; `run` and `skip` describe observed body counts, not the binary's internal policy.

| Caso | `viewValue` | `environment` | `stateWrite` |
|---|---|---|---|
| `Double` 0.0 → -0.0 | run / run / run | run / skip / skip | skip / skip / skip |
| `[Int]` same buffer | skip / skip / skip | skip / skip / skip | skip / skip / skip |
| `[Int]` rebuilt with same contents | run / skip / skip | skip / skip / skip | run / skip / skip |
| Equal long `String` in another buffer | run / skip / skip | run / skip / skip | run / skip / skip |
| Trivial `Equatable` ignores changed field | run / run / run | run / skip / skip | skip / skip / skip |
| Trivial `Equatable` always false, bytes equal | skip / skip / skip | skip / skip / skip | skip / run / run |
| Trivial `Equatable` always true, bytes differ | run / run / run | run / skip / skip | skip / skip / skip |
| Equal / different `Int` (control) | skip×3 / run×3 | skip×3 / run×3 | skip×3 / run×3 |

### What these data establish

- The sites behave differently. `Double` 0.0→-0.0 is observed as a change for `viewValue`, and as equal when warm for `environment` and `@State`.
- For custom trivial types, the view site does not follow the type's `==`; it decides based on bytes. Warm `@State` matches the custom `==` in both adversarial controls.
- In the observed warm cases, environment matches `@State`, but it may perform one extra cold evaluation for signed zero, long strings, and structs with custom `==`. This agreement is not generalized to unmeasured types.
- For a rebuilt Array and a long String in another buffer, `viewValue` and `@State` perform one extra initial evaluation, then skip the next two. This confirms that cold and warm states must be treated separately.
- The harness's `==` counts `body` executions; it does not identify which internal SwiftUI/AttributeGraph comparison routine caused each count.

### Environment and command

The saved manifest for `tools/parity-AttributeGraph/Compare` pointed to a deleted `tools` package. The harness sources were copied unchanged to `/private/tmp/ag-policy-native-probe`; only the temporary manifest was adjusted to depend on the local `AttributeGraph` package. Release build: `xcrun swift run --disable-sandbox --scratch-path /private/tmp/ag-policy-scratch -c release --package-path /private/tmp/ag-policy-native-probe Compare 'Double 0.0 -> -0.0'`, using Xcode 26.2 / Swift 6.2.4 and `SAG_REPS=3`; the remaining filters ran against the built binary with the same repetition count. `sw_vers`: macOS 15.8.3, build 24H241; architecture arm64.

**Still pending:** measure representative composite values containing mixed fields (`Double` plus a reference/`String`), optionals, tuples, and enums on this OS version, and distinguish an interactive test app from the harness counts. These data revisit cases from 15.7.9, but do not validate all of H3 or every conclusion in `DISENO-M2.md`. The engine was not changed and no suites were run.

### R5 expansion of the policy matrix (macOS 15.8.3)

The R5 matrix expanded measurements to 17 composite scenarios across the three sites, with three replacements per scenario (cold/warm/warm). It included mixed and nested structs, non-`Equatable` trivial structs, `Equatable Mixed`, `Double?`, an enum with a `Double` payload, tuples, closures, `Any`, and `any Equatable`. Full native results: `/private/tmp/ag-policy-r5-macos-15.8.3.log`; a summary is in `ESCENARIO-OBSERVABLE-STATE.md`.

The matrix confirms that one rule should not be assigned to all three sites: several equal values trigger one cold execution and none of the two warm updates, while `@State` and `viewValue` differ on adversarial `==` controls. `environment` showed a cold execution for many values that later suppressed warm updates. `Any` and `any Equatable` also ran once when cold and skipped when warm at all three sites. These are observations of `body`, not identifications of the internal comparison functions.

**Command:** `SAG_REPS=3 /private/tmp/ag-policy-scratch/arm64-apple-macosx/release/Compare 'R5'`; macOS 15.8.3 (24H241), arm64; three repetitions per scenario; process exited successfully. No engine changes or tests were made. Running the full `DISENO-M2.md` matrix with additional controls and separating cold-update effects from the underlying comparison mechanism remain pending.

## 25. SwiftUI binary inspection: `@State` and environment

Static inspection of the **macOS 15.8.3 (24H241), arm64** runtime. UUIDs queried with `xcrun dyld_info -uuid`: SwiftUI `5C72517F-A892-3DA7-802E-A46CBD12E462`, SwiftUICore `6890D0C7-F5AE-3146-AB4C-9C73CC20DC72`, and AttributeGraph `B8871E2F-044F-31C5-944E-9655E0979E9A`.

### `@State`

- `xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/SwiftUICore` locates `State._makeProperty` at offset `0x008A6338`; its disassembled thunk is at `0x1E78C5338` and branches to specialization `0x1E78C5A48`.
- At `0x1E78C5A88–0x1E78C5A90`, the specialization obtains metadata and the witness table for `AttributeGraph.External<Void>`. At `0x1E78C5AB4` it loads `w2 = 0x10`, which is the initializer's `flags` argument, **not** the comparison mode. At `0x1E78C5AC4` it calls `Attribute.init(body:value:flags:update:)`, and at `0x1E78C5ACC` it creates the weak signal attribute.
- The native implementation of `External.comparisonMode`, in AttributeGraph at `0x1B1A7C298`, executes `mov w0, #0x3; ret` (`0x1B1A7C29C`). The header queried with `rg` at `/private/tmp/sag-native-interfaces/AttributeGraph.framework/Headers/AGComparison.h` maps raw `3` to `AGComparisonModeEquatableAlways`. The `State` specialization passes the `External<Void>` witness to the attribute initializer; therefore, **the signal attribute created on this path uses `EquatableAlways` (raw 3)**. The `0x10` literal at the call site is not that mode.
- Limit: this identifies the mode of the `External<Void>` signal attribute. It does not by itself prove that the value stored in `@State` uses the same mode; the observed body and its update may follow another path.

### Environment

- `dyld_info -exports` locates `Environment._makeProperty` at offset `0x00675E58` (thunk `0x1E7694E58`, specialization `0x1E76961B0`) and `EnvironmentValues.setValue` at `0x00688928` (thunk `0x1E76A7928`, `_set` implementation at `0x1E76A792C`).
- The `_makeProperty` specialization constructs `EnvironmentBox` and adds it to the `DynamicPropertyBuffer`; `_set` operates on `PropertyList` and the environment tracker. The disassembled ranges contain no call site creating the value attribute with a constant `AGComparisonMode`, nor an explicit `comparisonMode` query that would identify the comparison mode for environment values.
- **Result: this binary does not confirm environment's internal comparison policy.** The observable matrix in §24 is insufficient to infer it.

### Comparison with `SwiftUICore` and commands

In `SwiftUICore/Sources/SAGCore/Views/State.swift:39–46`, the local engine creates the signal with `makeRule({ () }, comparison: .stateWrite)` and a `UInt64` version attribute using `.equatableAlways`. These are the policies declared by the local engine; they are not the same evidence as the native `External<Void>` signal above. The measured `@State` behavior in §24 also does not directly identify the policy of its internal signal.

Comandos usados para obtener los símbolos y desensamblar desde el dyld shared cache:

```bash
sw_vers
uname -m
xcrun dyld_info -uuid /System/Library/Frameworks/SwiftUICore.framework/SwiftUICore /System/Library/Frameworks/SwiftUI.framework/SwiftUI /System/Library/PrivateFrameworks/AttributeGraph.framework/Versions/A/AttributeGraph
xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/SwiftUICore
xcrun dyld_info -exports /System/Library/Frameworks/SwiftUI.framework/SwiftUI
xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUICore.framework/SwiftUICore > /private/tmp/ag-state-env-disassembly.txt
xcrun dyld_info -disassemble /System/Library/PrivateFrameworks/AttributeGraph.framework/Versions/A/AttributeGraph > /private/tmp/ag-attrgraph-disassembly.txt
```

An on-disk copy of SwiftUI could not be extracted: `dyld_shared_cache_util` is unavailable in this environment, and `SwiftUI.framework/Versions/A/SwiftUI` does not exist as a local file. `dyld_info` did resolve exports, UUIDs, and disassembly from the cache through the `/System/Library/Frameworks/SwiftUI.framework/SwiftUI` link; therefore this report cites decoded addresses but does not claim to have extracted the Mach-O. Neither the engine nor SwiftUICore was changed, and no tests were run.

## 26. Comparing the value written by `@State`

Static inspection of the **macOS 15.8.3 (24H241), arm64e** runtime. UUIDs: SwiftUI `5C72517F-A892-3DA7-802E-A46CBD12E462`, SwiftUICore `6890D0C7-F5AE-3146-AB4C-9C73CC20DC72`, and AttributeGraph `B8871E2F-044F-31C5-944E-9655E0979E9A` (`xcrun dyld_info -uuid <framework>`).

### Native write and comparison path

- `xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore | rg 'StateV12wrappedValuexvs'` locates the exported `State.wrappedValue` setter at offset `0x008A5BF8`. Shared-cache disassembly from `xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore` shows its implementation at `0x1E78C4BF8`, which calls specialization `0x1E78C5B98`.
- At `0x1E78C5B98–0x1E78C5BD8`, the specialization obtains `storage.location`; if present, it dispatches `set` through its witness table (`ldr [..,#0x80]` at `0x1E78C5BC4`, indirect call at `0x1E78C5BD8`). This matches `State.wrappedValue` in `SwiftUICore/Sources/SAGCore/Views/State.swift:20–26`, which delegates the write to `storage.location?.set(newValue)`.
- The concrete implementation `StoredLocationBase.set(_:transaction:)` is at `0x1E778C120`. The SwiftUI export gives offset `0x0076D120` (`xcrun dyld_info -exports ... | rg 'StoredLocationBaseC3set_11transaction'`). During the write, the path goes through comparison closure `0x1E778C7BC`, called from `0x1E778C2CC` in `StoredLocationBase.set`.
- In that closure, `0x1E778C85C` loads `w8 = 3` and `0x1E778C860` stores it as options. Then `0x1E778C87C–0x1E778C89C` prepares and invokes the Swift adapter `AttributeGraph.compareValues(_:_:options:)`. Thus **comparison of the old and new values is confirmed**: the requested mode is raw `3`, `EquatableAlways`, not bitwise comparison. The mode is identified using the enum in `AGComparison.h`, inspected with `cat /private/tmp/sag-native-interfaces/AttributeGraph.framework/Headers/AGComparison.h`.
- In the AttributeGraph adapter, `0x1B1A79230` combines the received options with `0x100` (`CopyOnWrite`), and `0x1B1A79234` calls `_AGCompareValues`. The header defines low bits `3` as `EquatableAlways` and `1 << 8` as `CopyOnWrite`; therefore, the effective options are `0x103`. The additional `0x100` does not change the comparison mode.

### Comparison with the engine and observable measurements

- The local engine declares `ValuePolicy.stateWrite` in `AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ValuePolicy.swift`; `ValueComparator` implements it as `ComparisonPlan.Mode.state`. That policy applies `==` to `Equatable` values/leaves (including trivial types), and uses byte comparison for leaves without an applicable `Equatable` comparison. It is not a direct call to native `EquatableAlways`, although both paths use `Equatable` equality in the measured cases.
- `docs/AttributeGraph/ESCENARIO-OBSERVABLE-STATE.md` reports that, in the tested warm controls, `@State` follows the type's `==`: signed zero is equal; an `Equatable` whose `==` always returns `false` triggers an update; and one that ignores a field can suppress it. This agrees with the confirmed native path, but **does not prove universal equivalence** for all composite types, non-`Equatable` fields, padding, or special representations.
- This analyzes comparison of the value stored by `@State`, not the `External<Void>` signal in §25. That signal had its own raw `3` `comparisonMode`; this section separately confirms that the value setter also calls `compareValues` with mode raw `3`.

### Commands and limitations

Comandos usados (todos de lectura/desensamblado; no se ejecutaron pruebas):

```bash
xcrun dyld_info -uuid /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore /System/Library/PrivateFrameworks/AttributeGraph.framework/Versions/A/AttributeGraph
xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore | rg 'StateV12wrappedValuexvs'
xcrun dyld_info -exports /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI | rg 'StoredLocationBaseC3set_11transaction'
xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI > /private/tmp/ag-state-write-swiftui-disassembly.txt
xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore > /private/tmp/ag-state-write-swiftuicore-disassembly.txt
xcrun dyld_info -disassemble /System/Library/PrivateFrameworks/AttributeGraph.framework/Versions/A/AttributeGraph > /private/tmp/ag-attrgraph-disassembly.txt
```

SwiftUI reexports SwiftUICore (`xcrun dyld_info -linked_dylibs /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI`), which is why the Swift setter implementation is located in SwiftUICore disassembly. The addresses correspond to dyld shared-cache contents; no claim is made that a standalone Mach-O was extracted. No code was changed and no suites or benchmarks were run.

## 27. VALUES regressions after `4d4a7e8`: review of three seeds

Seeds 53, 136, and 237 were reviewed using the parent/candidate control already recorded in §23. The control exported parent `4d4a7e8^` and the fixture to `/private/tmp/ag-values-parent-control/AttributeGraph`, built them with `tools/GraphContinuationProbe/build.py` in Debug and Release, and ran `compare.py` against the same native binary. The parent matched all three seeds in both configurations; candidate `4d4a7e8` reproduced the divergences below. The `4d4a7e8^..4d4a7e8` diff changes the `Attribute(value:)` policy from `.equatableAlways` to `.bitwise` in `Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`.

| Semilla | Configuración con diferencia | Primera divergencia nativo vs motor | Clasificación y operación |
|---|---|---|---|
| 53 | Debug and Release | op 21: `val_rd:v1(out=0,ec=1)` vs `ec=2`; the observed value matches. | Counter only. The divergence appears when reading `v1` at op 21; relevant recorded writes are `-0.0` at op 12 and `0.0` at op 20. |
| 136 | Debug; Release matches | op 22: `val_rd:v0(out=3,ec=1)` vs `ec=2`; the observed value matches. | Counter only. The divergence appears when reading `v0` at op 22; §23 identifies `v0` as an `Array` and records an equal write at op 15. |
| 237 | Debug and Release | op 29: `val_rd:v0(out=0,ec=1)` vs `ec=2`; the observed value matches. | Counter only. The divergence appears when reading `v0` at op 29; the relevant preceding write is `-0.0` at op 23. The op 30 write occurs after this first difference. |

**Cause and scope of the evidence.** The parent/candidate control causally attributes this set of regressions to `4d4a7e8`: the parent does not show them and the candidate does; the commit changes only the `Attribute(value:)` creation policy. The cause at the change level is therefore `.bitwise` on that path. All three divergences are extra evaluations (`ec=`), not value differences. This **does not** prove that direct bitwise comparison is wrong for `Attribute(value:)`, whose measured native behavior is in §§12–19; nor does it identify which subsequent invalidation decision turns each write into an extra evaluation. There is no byte-by-byte dump per write for these traces. The individual mechanism remains unresolved.

**Comandos/evidencia.** El control previo quedó registrado en §23: `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-parent-control/debug --configuration debug` y el equivalente `--configuration release`, seguido de `python3 tools/GraphContinuationProbe/compare.py` para `VALUES`, starts `53 136 237`, count `1`. En esta revisión se intentó reconstruir la evidencia en scratch nuevo con `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-audit-current-debug --configuration debug`; falló antes de lanzar los binarios porque no está instalado el módulo temporal `AttributeGraph` en `/private/tmp/sag-native-interfaces` (`no such module 'AttributeGraph'`, log `/private/tmp/ag-values-audit-current-debug/build-native-debug.log`). Por ello, las cifras de la tabla son la evidencia conservada en §23, no una reproducción nueva de este turno.

## 28. Policy inventory for SwiftUICore `makeInput` and `makeRule` calls

Method: `rg -n 'makeInput\(|makeRule\(' SwiftUICore/Sources --glob '*.swift'` finds **73 call sites**. `Graph.makeInput` and both `Graph.makeRule` overloads declare `comparison: ValuePolicy = .viewValue` (`AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift:465,717,729`). Therefore, sites listed as default effectively use `.viewValue`. This inventories literal invocations; `makeStatefulRule` and `makeMap` are excluded.

### Explicit sites: 21

| Política suministrada | Llamadas exactas y papel |
|---|---|
| `.stateWrite` — 1 | `Views/State.swift:41`: señal `Attribute<Void>` de `@State`. **No compara el `Value` almacenado**; `StoredLocation.set` en `Views/StoredLocation.swift:49–61` encola la escritura y `applyWrite` en líneas 63–68 asigna siempre, incrementa `version` e invalida después la señal. |
| `.comparison(.equatableAlways)` — 1 | `Views/State.swift:44`: input `UInt64 versionAttr` de `@State`; compara la versión, no el valor genérico de `@State`. |
| `.comparison(.equatableUnlessPOD)` — 19 | `Views/AnyView.swift:41` (vista dinámica); `Views/TupleView.swift:68,192,203,206,219,222,226,242` (entradas de vistas hijas); `Layout/HStack.swift:75` (vista hija); `Views/View.swift:136` (resultado de `OptionalUnwrapRule`; el argumento explícito está en línea 138); `Host/GraphHost.swift:76–82` (Time, EnvironmentValues, Transaction, dos seeds, hidden-for-reuse y preference keys) y `Host/GraphHost.swift:423` (vista raíz). |

The raw `3` for `@State` confirmed in §26 belongs to comparison of the value written by the native setter; in the SwiftUICore calls above, raw `3` appears on `versionAttr`, while the signal uses `.stateWrite`. The local code does not declare a `makeInput`/`makeRule` call applying `0x103` to the generic value stored by `@State`.

### Sites inheriting the `.viewValue` default: 52

Each number is a source line containing a call; all use the default from `Graph.swift:465` or `717/729`.

| Archivo | Líneas | Papel observado en el código |
|---|---|---|
| `Views/ForEach.swift` | 45 | vista hija |
| `Views/ConditionalContent.swift` | 31, 36 | vista de cada rama |
| `Views/TupleView.swift` | 87, 97, 132, 138 | outputs `DisplayList` y `LayoutComputer` |
| `Views/VisualModifiers.swift` | 60, 96, 181 | outputs `DisplayList` |
| `Views/View+Modifiers.swift` | 31, 47, 100, 137, 149 | `LayoutComputer` y outputs `DisplayList` |
| `Views/View+Modifiers.swift` | 181 | regla `ChildEnvironment` derivada del environment padre y del modifier |
| `Text/Text.swift` | 89, 111 | outputs `LayoutComputer` y `DisplayList` |
| `Layout/LazyHStack.swift` | 33, 45 | regla de contenido y `LayoutComputer` |
| `Layout/LazyGrid.swift` | 36, 48, 102, 114 | reglas de contenido y `LayoutComputer` |
| `Layout/GridRow.swift` | 27, 41 | regla de contenido y `LayoutComputer` |
| `Layout/VStack.swift` | 38, 52 | `LayoutComputer` y `DisplayList` |
| `Layout/Layout.swift` | 103, 121 | regla de contenido y `LayoutComputer` |
| `Layout/LazyVStack.swift` | 33, 45 | regla de contenido y `LayoutComputer` |
| `Layout/Grid.swift` | 33, 47 | regla de contenido y `LayoutComputer` |
| `Layout/GeometryReaderAndAnchors.swift` | 74 | regla de contenido |
| `Layout/ZStack.swift` | 36 | `LayoutComputer` |
| `Preferences/PreferenceBridge.swift` | 17 | regla combinadora de preferencias |
| `Drawing/Color.swift` | 59, 69 | outputs `LayoutComputer` y `DisplayList` |
| `Drawing/Image.swift` | 70, 88 | outputs `LayoutComputer` y `DisplayList` |
| `Drawing/ShapeStylesAndViews.swift` | 80, 106, 140, 166, 200, 226 | outputs `LayoutComputer` y `DisplayList` |
| `Drawing/Path.swift` | 163, 173 | outputs `LayoutComputer` y `DisplayList` |
| `Drawing/RadialGradient.swift` | 40, 83 | `LayoutComputer` |
| `Drawing/LinearGradient.swift` | 76 | `LayoutComputer` |

The 52 defaults are not evidence that all these values have native `viewValue` semantics; they are the policy assigned by default in the engine. Each role label is inferred from the type/variable surrounding the call in the referenced file.

### Comparison with measurements and discrepancies to review

- **`Attribute(value:)`:** §§12–19 and §22 measure the Apple-constructor path and support `.bitwise` there. None of the 73 inventoried calls is a literal `Attribute(value:)` invocation; that conclusion must not be automatically extended to every SwiftUICore input.
- **Views and `viewValue`:** the matrix in `ESCENARIO-OBSERVABLE-STATE.md` (initial and R5 sections) shows that, in tested cases, view POD values compare by bytes even with adversarial `==`, while composites may use field equality and have an extra cold pass. Explicit `.equatableUnlessPOD` sites and the 52 `.viewValue` defaults agree in several measured controls, but universal equivalence is unproven: `.equatableUnlessPOD` falls back to bytes for a non-POD, non-Equatable value as a whole, while `.viewValue` may traverse fields. Unmeasured view aggregates remain pending.
- **`@State`: static discrepancy identified.** Native compares the value proposed by the setter with `compareValues`, mode `EquatableAlways` plus COW (`0x103`, §26), and warm measurements in `ESCENARIO-OBSERVABLE-STATE.md` show suppression/updates according to `==` in adversarial controls. In SwiftUICore, `.stateWrite` applies to the `Void` signal (`State.swift:41`), not to `Value`; `StoredLocation.applyWrite` always replaces the value and increments the version (`StoredLocation.swift:63–68`), whose attribute is `.equatableAlways` (`State.swift:44`). **By static inspection**, the local setter has no equality guard on the proposed value before updating the version and invalidating. This differs from the equal warm native cases and warrants a targeted test; no test ran in this block, so this is not claimed as a dynamic reproduction.
- **Environment:** there is a root `EnvironmentValues` input using `.equatableUnlessPOD` (`GraphHost.swift:77`), `ChildEnvironment` rules defaulting to `.viewValue` (`View+Modifiers.swift:181`), and environment getters/transforms outside these 73 calls. This inventory has no direct call using `ValuePolicy.environment`. §§24–26 and `ESCENARIO-OBSERVABLE-STATE.md` show cold/warm differences and do not confirm a single native internal policy for environment. **Result: universal agreement or disagreement cannot be claimed**; the root input and derived rules must be audited separately.
- **Other internal outputs:** `DisplayList`, `LayoutComputer`, content rules, preferences, `Time`, `Transaction`, seeds, and host flags have no per-type native matrix in §§12–26. Their defaults are current engine choices, not measured policies; validation against the oracle remains open.

**Inventory commands and references:** `rg -n 'makeInput\(|makeRule\(' SwiftUICore/Sources --glob '*.swift'` (73 sites); `rg -n 'func make(Input|Rule)|comparison:.*=' AttributeGraph/Sources/SwiftAttributeGraph --glob '*.swift'` (defaults); review of `Graph.swift:465,717,729`, `State.swift:20–51`, `StoredLocation.swift:49–68`, `ValueComparator.swift:36–65`, and `ComparisonPlan.swift:1–85`; measurements in §24, §26, and `ESCENARIO-OBSERVABLE-STATE.md`. No code was changed and no tests were run.

## 29. Characterization test for `@State` writes in SwiftUICore

Added [StateWritePolicyTests.swift](../../SwiftUICore/Tests/SAGCoreTests/StateWritePolicyTests.swift), with a test that observes dependent-rule reevaluations after an equal and a different `@State` write. It covers `Int`, `Double` (`+0.0` → `-0.0`), an `Array` with equal contents, and an `Equatable` type whose equality treats two different representations as equal. The expectation encodes measured warm behavior: `Equatable` equality should not reevaluate; a different value should.

**Verification result:** attempted `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-state-red --filter StateWritePolicyTests` from `SwiftUICore`, with isolated caches and output at `/private/tmp/sagcore-state-red-build.log`. The package did not compile the test: `AnimatableValueRule`, `DisplayListItemRule`, and `ViewBodyRule` do not conform to `StatefulRule`, which now requires `mutating func updateValue()`. Therefore, the assertion neither failed nor passed; the test was written but **has not been demonstrated as a red test**. No production code or `SwiftAttributeGraph` was changed in this task.

**Proposal, not implemented:** compare the proposed value with the stored value on `StoredLocation`'s write path using the same policy observed in `StoredLocationBase.set` (`compareValues`, options `0x103`, §26), before queuing/applying the write that increments the version and invalidates the signal. The comparison must apply to the stored generic value; `.stateWrite` on `Attribute<Void>` is only the signal and is insufficient. The gate should suppress mutation only when comparison reports equality, preserving the write and invalidation for different values. The engine comparator is not changed in this task.

**Related tests:** the new test covers the four types/cases and expects reevaluation for a different value. `SwiftUICore/Tests/SAGCoreTests/EnvironmentTests.swift` already characterizes equality cuts for `EnvironmentValues`, and `ViewInputsOutputsTests.swift` characterizes a cut for an equal view; neither tests `@State` writes, and neither should change because of this adjustment. The blocked build prevented verification of the new test and suite.

## 30. Repeating VALUES seeds 53, 136, and 237 in Debug and Release

`/private/tmp/sag-native-interfaces/AttributeGraph` was regenerated to restore the missing module that prevented the probe from compiling. `tools/NativeProbe/run.py` was used only to prepare interfaces and the local SDK stub; the general probe was not run. The `GraphContinuationProbe` fixture was then built in both configurations, and each seed was repeated three times with `compare.py`, phase `VALUES`, 40 operations, one worker, and one process per seed. The engine binaries were built from the checkout at `HEAD 4d4a7e8`.

| Semilla | Debug, 3 repeticiones | Release, 3 repeticiones | Primera diferencia | Clasificación |
|---|---|---|---|---|
| 53 | Difference in all 3 | Difference in all 3 | op 21: native `val_rd:v1(out=0,ec=1)`, engine `val_rd:v1(out=0,ec=2)` | Evaluation counter only; value matches. |
| 136 | Difference in all 3 | No differences in all 3 | op 22 in Debug: native `val_rd:v0(out=3,ec=1)`, engine `val_rd:v0(out=3,ec=2)` | Counter only; Debug and Release differ. |
| 237 | Difference in all 3 | Difference in all 3 | op 29: native `val_rd:v0(out=0,ec=1)`, engine `val_rd:v0(out=0,ec=2)` | Evaluation counter only; value matches. |

**Cause and limitations.** The configuration-dependent result is confirmed for seed 136; its Debug divergence is therefore not generalized to Release. The parent/candidate control documented in §23 reports that parent `4d4a7e8^` matches these seeds and the candidate shows the differences; the commit diff changes `Attribute(value:)` comparison from `.equatableAlways` to `.bitwise` (`Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`). This supports the policy change as the commit-level cause of the new differences. Current traces show only extra reevaluation with an unchanged output value; they do not identify the internal transition that raised `ec`, nor demonstrate a failure of direct byte comparison. The specific mechanism remains open.

**Proposed scoped correction, not implemented:** do not globally revert `.bitwise`, because that would remove the 161 VALUES matches recorded in §22. First isolate a minimal failing sequence for each counter-only divergence class and confirm, from native and engine output, where the comparator decides to update. Then introduce a more specific policy/branch at the creation or write site that reproduces the native policy measured there, while retaining `.bitwise` for the `Attribute(value:)` cases that explain the 161 recovered seeds. Do not assign a policy by type without measuring the same operation and type natively.

**Commands and results:** interfaces were prepared with `prepare_interfaces(Path('/private/tmp/sag-native-interfaces'), sdk)` from `tools/NativeProbe/run.py` (completed after network access was enabled); `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-recheck-debug --configuration debug` and the corresponding `--configuration release` both completed. For each repetition, `compare.py` was invoked with `native-debug` and `own/arm64-apple-macosx/debug/Probe` (or their Release equivalents), using `--phases VALUES --starts 53 136 237 --count 1 --ops 40 --workers 1` and a distinct `--output` path (`repeat-1`, `repeat-2`, `repeat-3`). Logs, `summary.json`, and traces are under `/private/tmp/ag-values-recheck-debug/` and `/private/tmp/ag-values-recheck-release/`. Production code was not edited and the AttributeGraph suite was not run.

## 31. Diagnosing `StatefulRule` conformance in SwiftUICore

### Observed build

From `SwiftUICore`, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift build --disable-sandbox --scratch-path /private/tmp/sagcore-diag-build` exited with **code 1**. Full output: `/private/tmp/sagcore-diag-build-final.log`. The compiler reports that `AnimatableValueRule`, `DisplayListItemRule<V,S,T>`, and `ViewBodyRule<V>` do not conform to `StatefulRule`, whose requirement is `mutating func updateValue()` with no arguments (`AttributeGraph/Sources/SwiftAttributeGraph/Rule/StatefulRule.swift:16`).

The filtered test command `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-diag-test --filter StateWritePolicyTests` exited with **code 1**; full output: `/private/tmp/sagcore-diag-test.log`. It stopped on the same conformance errors while emitting the SAGCore module. `StateWritePolicyTests` did not run, so this does not establish a red or green result for the `@State` assertions.

### Rule-by-rule diagnosis

| Regla | Implementación actual | Origen según `git blame`/`git log` | Diagnóstico y ajuste mínimo propuesto |
|---|---|---|---|
| `AnimatableValueRule` | `public mutating func updateValue(_ context: inout RuleContext<Double>)` (`SwiftUICore/Sources/SAGCore/Animation/AnimatableValueRule.swift:46`) | Commit `76c636b`, 2026-11-20, `Add C9 step 1: animatable value jumps without animation`. | Old signature. Change it to `public mutating func updateValue()` and replace `context.value`/`context.hasValue` accesses with the protocol's `value`/`hasValue` properties in the active context. |
| `DisplayListItemRule` | `public mutating func updateValue(_ context: inout RuleContext<DisplayListItem>)` (`SwiftUICore/Sources/SAGCore/DisplayList/DisplayListItemRule.swift:70`) | Commit `5e5986a`, 2026-11-20, `Add C8 display list item rule with content exclusion cut`. | Old signature. Change it to `public mutating func updateValue()` and use `StatefulRule`'s active `context` property for `anyInputsChanged`, preserving the other reads and writes. |
| `ViewBodyRule` | `mutating func updateValue(_ context: inout RuleContext<V.Body>)` (`SwiftUICore/Sources/SAGCore/Views/View.swift:66`) | Commit `a115f96`, 2026-11-24, `fix(view): bind dynamic properties to GraphHost and pass host in GraphInputs`. | Old signature. Change it to `mutating func updateValue()` and write the result through `StatefulRule`'s `value` property; retain `DynamicPropertyCache` initialization. |

### Classification and source of the mismatch

This is not a simple rename: each type has a similarly named method, but **its signature does not meet the current requirement**, so the exact `updateValue()` witness is missing. In M3, commit `aae466c` (2026-11-14), the protocol originally required `mutating func updateValue(_ context: inout RuleContext<Value>)`. Commit `b98f4c1` (2026-11-27) changed the API to the no-argument form and added an active context (`ThreadLocalGraph`); its description says existing test rules were migrated to the new form. The three SwiftUICore implementations retained the old signature, leaving their conformances stale across the two repositories' API change.

**Scope of this entry:** diagnosis and proposal only. The three changes were not applied, and `SwiftAttributeGraph` was not modified. `StateWritePolicyTests` still has not run; the next step requires authorization to update the core rules and rerun the filter.

## 32. Migrating core rules to the current `StatefulRule` signature and testing `@State`

### Changes in SwiftUICore

Only the three rules whose signatures did not conform to `StatefulRule.updateValue()` were updated:

- `Sources/SAGCore/Animation/AnimatableValueRule.swift`: `updateValue(_ context: inout RuleContext<Double>)` is now `updateValue()`; the body uses `hasValue`, `value`, and `value = output` from the active context.
- `Sources/SAGCore/DisplayList/DisplayListItemRule.swift`: `updateValue(_ context: inout RuleContext<DisplayListItem>)` is now `updateValue()`; it retains `context.anyInputsChanged(...)` through the protocol's active property and writes with `value = ...`.
- `Sources/SAGCore/Views/View.swift`: `ViewBodyRule.updateValue(_ context: inout RuleContext<V.Body>)` is now `updateValue()` and writes with `value = v.body`.

The intended body behavior, `@State` policy, and `makeInput`/`makeRule` calls were not changed. `SwiftAttributeGraph` was not modified. `git diff --check` produced no output; the production diff contains only these signature and context-access substitutions.

### Build and focused test

From `SwiftUICore`, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift build --disable-sandbox --scratch-path /private/tmp/sagcore-block32-build` exited with **code 0**. Full output, including existing SwiftPM cache/deprecation warnings, is at `/private/tmp/sagcore-block32-build.log`. There were no additional API errors.

`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-test --filter StateWritePolicyTests` compiled and ran the test, but exited with **code 1** and 8 issues: in all four cases, after an equal write the counter was `2` instead of `1` (`StateWritePolicyTests.swift:56`), and after a different value it was `3` instead of `2` (line 63). Full output is at `/private/tmp/sagcore-block32-test.log`.

**Interpretation:** for `Int`, `Double` `+0.0 → -0.0`, an `Array` with equal contents, and the custom-`Equatable` type, an equal write did execute the dependent rule. The different write also produced an additional execution. Thus, this test demonstrates that the local setter does not suppress equal writes; it does not indicate that the final value is incorrect.

### Existing test suite

Se ejecutó `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-all` (**exit 1**, salida completa `/private/tmp/sagcore-block32-all.log`). El resumen de Swift Testing informó **471 tests en 124 suites y 11 incidencias**. Fallaron tres funciones de test: la nueva `equalStateWritesDoNotReevaluateAndDifferentWritesDo` (8 incidencias) y dos preexistentes:

- `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation`: conteos esperados `nodeCount=9` y `liveSubgraphCount=3`; observados `12` y `6` (`DynamicContainerTests.swift:305–306`).
- `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`: el orden observado pone `updateCallback` antes de `ruleRun`, distinto del orden esperado (`GraphHostTests.swift:373`).

Ambas pruebas preexistentes se repitieron aisladas y volvieron a fallar; logs: `/private/tmp/sagcore-block32-dynamic-filter.log` y `/private/tmp/sagcore-block32-graphhost-filter.log`. No se ejecutó una comparación de la suite contra el código previo a esta migración, así que no se atribuyen causalmente al cambio de firma. El resto no reportó incidencias en la corrida completa.

**Comandos:** compilación y filtro arriba; suite completa; además los filtros `--filter step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` y `--filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`, con el mismo scratch de la suite y salida aislada en los logs indicados. No se modificaron otras reglas o APIs.

## 33. Baseline for the DynamicContainer and GraphHost failures

### Isolated runs on the current working tree

Each test was run three times in `SwiftUICore`, using `--skip-build` after the initial build and filtering by exact test name. All six runs were stable:

| Test | Corridas actuales | Resultado en cada corrida |
|---|---|---|
| `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` | `/private/tmp/sagcore-dynamic-r1.log` through `r3.log` | All 3 fail at `DynamicContainerTests.swift:305–306`: `nodeCount=12` vs. `9`; `liveSubgraphCount=6` vs. `3`. |
| `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead` | `/private/tmp/sagcore-graphhost-r1.log` through `r3.log` | All 3 fail at `GraphHostTests.swift:373`: `updateCallback` is observed before `ruleRun`, while the test expects `ruleRun` before `updateCallback`. |

Representative command: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --skip-build --scratch-path /private/tmp/sagcore-block32-all --filter <exact-test-name>`. Each run has a separate log; the full suite log is `/private/tmp/sagcore-block32-all.log`.

### Baseline before the protocol signature change

`SwiftUICore` is a Git repository: `git -C SwiftUICore rev-parse --show-toplevel` returns `.../SwiftUICore`, `HEAD=e837d01`, and `git show HEAD:<file>` confirms that all three rules retain the old parameterized signature. Clean temporary worktrees were prepared for `SwiftUICore@e837d01` and `AttributeGraph@f66c595` (`b98f4c1^`), together with the local `CoreGraphics` checkout linked at the required relative path. The initial filtered run built the targets and ran each test; both tests were then repeated three times using the built binary:

| Test | Corridas de línea base | Clasificación |
|---|---|---|
| `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` | 3/3 fail identically at lines 305–306 (`12` vs. `9`; `6` vs. `3`). Logs `/private/tmp/sagcore-baseline-dynamic-r1.log` through `r3.log`. | **Already failed at baseline**; it is not a regression introduced by the signature change or later engine commits. |
| `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead` | 3/3 pass. Logs `/private/tmp/sagcore-baseline-graphhost-r1.log` through `r3.log`. | **Did not fail at baseline.** The current failure appears in a later engine revision. |

The first baseline run built against `AttributeGraph@f66c595` and `SwiftUICore@e837d01`; repetitions used `--skip-build`. Worktrees were created with `git -C AttributeGraph worktree add --detach ... f66c595` and `git -C SwiftUICore worktree add --detach ... e837d01`. From the core worktree, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-baseline-scratch --filter <exact-test-name>` was run; outputs are under `/private/tmp/sagcore-baseline-*.log`.

### Focused bisect of the GraphHost failure

To compare engine revisions from `b98f4c1` through `4d4a7e8`, another temporary core copy at `e837d01` was used, containing only the three signature adaptations already present in the current working tree; the actual worktree was untouched. Commits on the first-parent chain were tested, each with a fresh scratch directory to avoid reusing build artifacts from another revision. Command at each point: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path <commit-scratch> --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`. Results: `b98f4c1` passes; `d37c34f` passes; `de6db48` passes; `0992676` passes; `0c7b23d` fails; `8755b54` fails; current `4d4a7e8` fails. Bisect logs are under `/private/tmp/ag-graphhost-bisect/test-*.log`.

**First commit on the tested first-parent chain to introduce the observed failure:** `0c7b23d` (`fix(shared): align context counters and update requests with native behavior`), Nov. 28. Its direct parent `0992676` passes the test, while `0c7b23d` fails. The test's expected order of update callback and rule evaluation no longer matches. The diff was reviewed with `git -C AttributeGraph show 0c7b23d -- Sources/SwiftAttributeGraph/Graph/Graph.swift Sources/SwiftAttributeGraph/Subgraph/Graph+NodeCache.swift`; it adds draining pending callbacks at the start of `Graph.update` and routes `setNeedsUpdate`/callbacks through the active context.

**Likely cause (inferred):** in `Sources/SwiftAttributeGraph/Graph/Graph.swift`, the commit adds this drain at the beginning of `Graph.update`: `if isValid(subgraph), hasAnyPendingUpdateCallback { flushUpdateCallbackIfReady() }`. The commit message says pending callbacks are drained before `Subgraph.update` selects attributes. This directly matches the newly observed order (`updateCallback` before `ruleRun`) and the opposite order expected by the test. The run establishes a temporal correlation with `0c7b23d`, and the diff provides a consistent mechanism; by itself, it does not prove that this line is the sole cause.

**Likely `DynamicContainer` cause (inferred):** the failure reproduces with engine `b98f4c1^`. The test expects an immediate removal requested during evaluation to return three attributes and three subgraphs to the baseline count, but the engine retains the excess in all three runs. This is a pre-existing dynamic-subgraph cleanup/counting issue in the rule-invalidation scenario, not caused by the signature migration or commits after `b98f4c1`. The internal mechanism was not isolated further.

The temporary worktrees were removed afterward. No benchmark was run, and no production or test code was changed in the current repositories. This section is the only persistent addition from this audit.

## 34. Native callback order during the GraphHost render bracket

### Origin of the test expectation

`git log -S'renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead' -- Tests/SAGCoreTests/GraphHostTests.swift` locates its introduction in `44f23d3` (2026-11-20), commit **“Implement C2a full host update transaction cycle and continuation retry”**. `git blame -L 360,381 -- Tests/SAGCoreTests/GraphHostTests.swift` attributes the bracket comment and the expected `ruleRun`-before-`updateCallback` lines to that commit (`GraphHostTests.swift:360-381`). The comment cites `FASE2 §3.1-3.2`, whose diagram lists `ViewGraph.updateOutputs` before `AGGraphGetWeakValue`; it does not provide a measurement directly comparing the callback with rule execution. The test itself says the callback is drained during the weak read (`GraphHostTests.swift:371-378`).

The expectation was therefore written as part of the test model in `44f23d3`, based on the documented render bracket, but **does not cite native evidence for the relative order of `ruleRun` and `updateCallback`**. An earlier test, `updateCycleWithExplicitSetNeedsUpdateDeferredCallbackTransactionAndRootRuleRead`, already expected `updateCallback` before `ruleRun` for a direct root read (`GraphHostTests.swift:134-140`). These are different paths, and the bracket test does not explain the difference with a measurement.

### Order observed in the native binary

The available SwiftUICore dump is `NativeAttributeGraphBackendProbe/core/SwiftUICore_full_disass.txt`, image UUID `6890D0C7-F5AE-3146-AB4C-9C73CC20DC72`; its header in `SWIFTUICORE_FASE2_CICLO_GRAPHHOST.md:1` identifies it as macOS 15.8, with cache UUID `32E86D52-632D-3AF0-A485-E33C040789A0`. During this audit, `sw_vers` reported macOS 15.8.3, build `24H241`, but **I could not prove that the SwiftUICore dump corresponds exactly to patch release 15.8.3**. `dwarfdump --uuid tools/scratch/extracted_binaries/SwiftUICore` confirmed the image UUID. Direct extraction could not be repeated: the framework does not exist as a file at `/System/Library/Frameworks/SwiftUICore.framework`, `dyld_shared_cache_util` is unavailable through `xcrun`, and `dyld_info -disassemble` on the extracted image warns `__DATA_CONST segment missing SG_READ_ONLY flag` and produces no usable disassembly. The saved dump was used and its UUID verified; the patch version was not silently assumed.

In that dump, `ViewRendererHost.render(interval:updateDisplayList:targetTimestamp:)` starts at `0x1e7a2fc58`; closure #2 starts at `0x1e7a32b90` (`nm -nm tools/scratch/extracted_binaries/SwiftUICore` and `f2_calls.txt`). Disassembly of the closure shows this sequence:

1. `0x1e7a32c54`: `Update.dispatchActions()`.
2. `0x1e7a32c64`: `ViewGraph.beginNextUpdate(at:)`.
3. `0x1e7a32c6c`: `ViewGraph.updateOutputs(async: false)`.
4. `0x1e7a32c70`: `Update.dispatchActions()` y, más tarde, `0x1e7a32d70`: `AGGraphGetWeakValue`.

Inside `ViewGraph.updateOutputs(async:)` (`0x1e7a3cf18`), calls occur in this order: `GraphHost.instantiateIfNeeded()` (`0x1e7a3cfbc`), then `AGSubgraphUpdate` (`0x1e7a3d0a0`), according to `SWIFTUICORE_FASE2_CICLO_GRAPHHOST.md:3.1-3.2` and `f2_calls.txt`. SwiftUICore does not explicitly call the callback in this code; it was registered from `GraphHost.init(data:)` (`0x1e7679988`, `FASE2 §1.3`).

The relative order of callback and rules is confirmed in native AttributeGraph for macOS 15.8.3: `AttributeGraph-15.8.3-decompiled/misc/1b1a5cc84_AG_Subgraph_update.c`, function `AG::Subgraph::update` (`0x1b1a5cc84`), calls `Graph::call_update` when a callback is pending before checking state/flags and before initializing the subgraph and node traversal (C source, first executable lines after loading `Graph*`; see `sed -n '45,80p'`). The AttributeGraph 15.8.3 image is identified in `CONTINUACION-GPT-BLOQUE1.md:14-25` by UUID `B8871E2F-044F-31C5-944E-9655E0979E9A`. Taken together, the native path instantiates outputs, enters `AGSubgraphUpdate`, delivers the pending callback, and then evaluates rules. This ordering conclusion is direct for AttributeGraph 15.8.3; the link to the SwiftUICore call is based on the dump noted above, whose exact patch version remains unconfirmed.

### Current engine: three repetitions

Se ejecutó tres veces el filtro exacto desde `SwiftUICore`, reutilizando el binario ya compilado en el scratch de la auditoría anterior:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --skip-build --scratch-path /private/tmp/sagcore-block32-all --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead
```

All three exited with code 1 identically. Full logs: `/private/tmp/sagcore-order-current-r1.log`, `r2.log`, and `r3.log`. In each run, line 373 compares an expectation of `ruleRun` before `updateCallback` with the observed log `instantiateOutputs`, `updateCallback`, `ruleRun`, `readWeak`. Results did not vary between repetitions.

The change explaining the current order is in `AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift:382-384`: `Graph.update` calls `flushUpdateCallbackIfReady()` at the beginning, before traversing candidates on lines 401-408. `git show 0c7b23d` confirms it was added in `0c7b23d`, the first commit in the earlier bisect where this test failed; its parent `0992676` passed (`HALLAZGOS-VALUES.md:515-521`). The earlier block report also says native drains the callback before selecting attributes (`CONTINUACION-GPT-BLOQUE1.md:33-42`).

### Conclusión

**Conclusion (a), subject to the version limitation above:** the test expectation is outdated relative to the observed native behavior. The current engine delivers the callback before evaluating rules, matching native `AG::Subgraph::update` on macOS 15.8.3. This does not mean the test is permanently unnecessary: it should be retained as a render-bracket test only if its expectation is updated or a real SwiftUI measurement shows a different order. To resolve the version uncertainty specifically, the SwiftUICore UUID would need to be extracted and verified from the macOS 15.8.3 shared cache. Reopening the behavioral conclusion would require a native render trace recording both callback and rule execution in the same pass.

**Árbol de trabajo:** esta sección es la única edición de documentación de esta auditoría. No se modificaron código, pruebas ni commits.

## 35. GraphHost bracket expectation and proposed `@State` comparison

### Task 1: updated expectation

In `SwiftUICore/Tests/SAGCoreTests/GraphHostTests.swift`, test `renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`, only the log expectation was changed to put `updateCallback` before `ruleRun`. The assertion message now states that the callback is delivered before output rules run, and a comment cites `AG::Subgraph::update` and this section 34. Production code was not changed.

Comando ejecutado desde `SwiftUICore`:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-all --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --skip-build --scratch-path /private/tmp/sagcore-block32-all --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead
```

The initial run built and passed; both repetitions with `--skip-build` also passed: **3/3**, one test in one suite per run, no failures. Full outputs: `/private/tmp/sagcore-order-fixed-r1.log`, `r2.log`, and `r3.log`.

### Task 2: comparison change and tests

The write path that assigns the value, increments the version, and invalidates the signal is in `SwiftUICore/Sources/SAGCore/Views/StoredLocation.swift`. `applyWrite` now compares `_value` with the new value using `ComparisonOptions(mode: .equatableAlways).union(.copyOnWrite)` (raw `0x103`). If equal, it returns `false` without writing or incrementing the version; `StoredLocationWrite.apply` then does not invalidate the signal. If different, assignment, version increment, and invalidation are preserved.

Caller inventory: `rg -n '\\bapplyWrite\\(' SwiftUICore --glob '*.swift'` found one declaration and a single caller, `StoredLocationWrite.apply`; both are updated. No other callers appear in sources or tests.

Test `StateWritePolicyTests.equalStateWritesDoNotReevaluateAndDifferentWritesDo` passed. It covers `Int`, `Double` `0.0 → -0.0`, `[Int]` with equal contents, and a type whose custom `==` treats values 1 and 2 as equal. In all four cases, the equal write kept the evaluation count unchanged; the different-value control caused the second evaluation. Full output: `/private/tmp/sagcore-state-policy-after.log`.

The full suite, run with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-all`, ran 471 tests in 124 suites and ended with 2 issues, both in the known `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation`: `nodeCount` was 12 instead of 9 and `liveSubgraphCount` was 6 instead of 3 (`/private/tmp/sagcore-all-after-state.log`). `StateWritePolicyTests` passed, as did `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`. Compared with the previous run (471 tests, 11 issues: 8 from the new State test, 2 from DynamicContainer, and 1 from GraphHost), the same 2 DynamicContainer issues remain: the count dropped by 9, and no new failure appeared.

### Cold pass still pending for parity

The native matrix in `ESCENARIO-OBSERVABLE-STATE.md` records `@State` behavior for a rebuilt `[Int]` with equal contents as `run / skip / skip` across three repetitions; it also documents an extra cold pass for some equal Array and String representations. The current engine test confirms that an equal write of `[1, 2]` does not reevaluate from the first write. Therefore, the applied change does not reproduce native cold behavior for these cases. The policy was adjusted for the four requested cases, but this difference remains open and must be measured in a dedicated test before claiming collection parity.

`SwiftAttributeGraph` was not modified, the two DynamicContainer issues were not fixed, and no commit was made.

## 36. Site-by-site audit of SwiftUICore's 73 comparison calls

### Method and criteria

The search `rg -n 'make(Input|Rule)\(' SwiftUICore/Sources --glob '*.swift'` found **73 invocations**. Effective policy: omitted arguments use `.viewValue` (`AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift:465,717,729`); `.equatableUnlessPOD` uses the view plan for POD, `==` for non-POD Equatable, and bytes as a fallback (`AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ValueComparator.swift:38-46`); `.viewValue` traverses the view plan (`ValueComparator.swift:48-49`). The “native site” column identifies a functional equivalent; it does not claim that an Apple private function maps one-to-one to each invocation.

Conservative classification:
- **Matches (11):** invocations producing view/content values and using `.viewValue`; only the site policy matches representative measured cases, with no generalization to every concrete type.
- **Does not match (15):** at least one measured case contradicts the policy for the listed type/cycle. For generic view rows, this is a conditional mode incompatibility for the measured Equatable composites, not a claim that every use of the wrapper diverges.
- **Unmeasured (47):** no probe exists for the concrete site/type; a scenario is proposed in the final column.

Measurement references are the initial table and R5 expansion in `ESCENARIO-OBSERVABLE-STATE.md`; for `@State`, also §§26, 29, and 35 of this document. **Inferred:** the effect on body/rules when a potentially mismatching row is used with an untested type.

### Inventory of the 73 calls

Classification abbreviations: **C** = matches in representative measured cases; **N** = does not match the cited measured case; **M** = unmeasured. Proposed probe by row: **V** (view/composite), **E** (environment), **S** (cold State), **D** (DisplayList), **L** (layout), **P** (preferences), **H** (host internals).

| # | File:line | What it creates | Current policy | Native site | Result / evidence or scenario |
|---:|---|---|---|---|---|
| 1 | `Views/ForEach.swift:45` | Input de vista hija | `.viewValue` (default) | `viewValue` | C — tabla inicial, casos `viewValue`; V |
| 2 | `Views/ConditionalContent.swift:31` | Input de rama verdadera | `.viewValue` (default) | `viewValue` | C — tabla inicial; V |
| 3 | `Views/ConditionalContent.swift:36` | Input de rama falsa | `.viewValue` (default) | `viewValue` | C — tabla inicial; V |
| 4 | `Views/AnyView.swift:41` | Input de vista dinámica | `.equatableUnlessPOD` | `viewValue` | N — para composite no-POD Equatable medido, la comparación directa `==` no reproduce la pasada fría de `viewValue` (R5); V |
| 5 | `Views/State.swift:41` | Señal `Void` de escritura de `@State` | `.stateWrite`; el valor almacenado se compara aparte en `StoredLocation.swift` con `0x103` | `@State` | N — `[Int]` reconstruido igual: nativo ejecuta/salta/salta; el test local ahora suprime desde la primera escritura (§35); S |
| 6 | `Views/State.swift:44` | Input contador `UInt64` de versión | `.equatableAlways` | Otro: versión interna de State | M — no hay medición de este contador aislado; H |
| 7 | `Views/TupleView.swift:68` | Input de vista de tupla | `.equatableUnlessPOD` | `viewValue` | N — incompatibilidad para composite no-POD Equatable con pasada fría (R5); V |
| 8 | `Views/TupleView.swift:87` | Output `DisplayList` combinado | `.viewValue` (default) | Otro: display list | M — D |
| 9 | `Views/TupleView.swift:97` | Output `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 10 | `Views/TupleView.swift:132` | Output `DisplayList` combinado | `.viewValue` (default) | Otro: display list | M — D |
| 11 | `Views/TupleView.swift:138` | Output `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 12 | `Views/TupleView.swift:192` | Input vista `v4` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 13 | `Views/TupleView.swift:203` | Input vista `v0` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 14 | `Views/TupleView.swift:206` | Input vista `v1` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 15 | `Views/TupleView.swift:219` | Input vista `v0` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 16 | `Views/TupleView.swift:222` | Input vista `v1` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 17 | `Views/TupleView.swift:226` | Input vista `v2` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 18 | `Views/TupleView.swift:242` | Input vista `v3` | `.equatableUnlessPOD` | `viewValue` | N — composite no-POD Equatable/pasada fría (R5); V |
| 19 | `Views/VisualModifiers.swift:60` | Output `DisplayList` combinado | `.viewValue` (default) | Otro: display list | M — D |
| 20 | `Views/VisualModifiers.swift:96` | Output `DisplayList` combinado | `.viewValue` (default) | Otro: display list | M — D |
| 21 | `Views/VisualModifiers.swift:181` | Output `DisplayList` actualizado | `.viewValue` (default) | Otro: display list | M — D |
| 22 | `Views/View+Modifiers.swift:31` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 23 | `Views/View+Modifiers.swift:47` | `DisplayList` actualizado | `.viewValue` (default) | Otro: display list | M — D |
| 24 | `Views/View+Modifiers.swift:100` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 25 | `Views/View+Modifiers.swift:137` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 26 | `Views/View+Modifiers.swift:149` | `DisplayList` traducido | `.viewValue` (default) | Otro: display list | M — D |
| 27 | `Views/View+Modifiers.swift:181` | Regla `ChildEnvironment` | `.viewValue` (default) | `environment` derivado | N — el nativo environment omite las escrituras calientes de cero de signo, pero `viewValue` las ejecuta (tabla inicial); el posible extra de evaluación es inferido; E |
| 28 | `Views/View.swift:136` (argumento en 138) | Resultado de `OptionalUnwrapRule` (vista) | `.equatableUnlessPOD` | `viewValue` | N — para composite no-POD Equatable puede perder la pasada fría medida en R5; V |
| 29 | `Text/Text.swift:89` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 30 | `Text/Text.swift:111` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 31 | `Drawing/Color.swift:59` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 32 | `Drawing/Color.swift:69` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 33 | `Preferences/PreferenceBridge.swift:17` | Regla `PreferenceCombiner` | `.viewValue` (default) | Otro: preferencias | M — P |
| 34 | `Layout/GridRow.swift:27` | Regla de contenido de `GridRow` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 35 | `Layout/GridRow.swift:41` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 36 | `Host/GraphHost.swift:76` | Input `Time` inicial | `.equatableUnlessPOD` | Otro: tiempo del host | M — H |
| 37 | `Host/GraphHost.swift:77` | Input raíz `EnvironmentValues` | `.equatableUnlessPOD` | `environment` | N — el entorno nativo tiene ejecución fría adicional para casos que luego son iguales; `EnvironmentValues.==` compara el property list. La divergencia exacta del camino local no está aislada; discrepancia de política fría, mecanismo inferido; E |
| 38 | `Host/GraphHost.swift:78` | Input `Transaction` inicial | `.equatableUnlessPOD` | Otro: transacción | M — H |
| 39 | `Host/GraphHost.swift:79` | Input `VersionSeed` de actualización | `.equatableUnlessPOD` | Otro: semilla del host | M — H |
| 40 | `Host/GraphHost.swift:80` | Input `VersionSeed` de transacción | `.equatableUnlessPOD` | Otro: semilla del host | M — H |
| 41 | `Host/GraphHost.swift:81` | Input `isHiddenForReuse` | `.equatableUnlessPOD` | Otro: estado de reutilización del host | M — H |
| 42 | `Host/GraphHost.swift:82` | Input de `PreferenceKeys` | `.equatableUnlessPOD` | Otro: preferencias del host | M — P |
| 43 | `Host/GraphHost.swift:423` | Input de vista raíz | `.equatableUnlessPOD` | `viewValue` | N — para composites no-POD Equatable, modo `==` frente a la pasada fría por campos medida en `viewValue` (R5); V |
| 44 | `Layout/LazyGrid.swift:36` | Regla de contenido de `LazyVGrid` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 45 | `Layout/LazyGrid.swift:48` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 46 | `Layout/LazyGrid.swift:102` | Regla de contenido de `LazyHGrid` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 47 | `Layout/LazyGrid.swift:114` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 48 | `Layout/VStack.swift:38` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 49 | `Layout/VStack.swift:52` | `DisplayList` posicionada | `.viewValue` (default) | Otro: display list | M — D |
| 50 | `Layout/GeometryReaderAndAnchors.swift:74` | Regla de contenido de `GeometryReader` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 51 | `Layout/Layout.swift:103` | Regla de contenido de contenedor `Layout` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 52 | `Layout/Layout.swift:121` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 53 | `Layout/HStack.swift:75` | Input de vista hija | `.equatableUnlessPOD` | `viewValue` | N — para composite no-POD Equatable, puede suprimir la pasada fría que el nativo mide en R5; V |
| 54 | `Drawing/Image.swift:70` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 55 | `Drawing/Image.swift:88` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 56 | `Layout/Grid.swift:33` | Regla de contenido de `Grid` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 57 | `Layout/Grid.swift:47` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 58 | `Layout/ZStack.swift:36` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 59 | `Drawing/ShapeStylesAndViews.swift:80` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 60 | `Drawing/ShapeStylesAndViews.swift:106` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 61 | `Drawing/ShapeStylesAndViews.swift:140` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 62 | `Drawing/ShapeStylesAndViews.swift:166` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 63 | `Drawing/ShapeStylesAndViews.swift:200` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 64 | `Drawing/ShapeStylesAndViews.swift:226` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 65 | `Drawing/Path.swift:163` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 66 | `Drawing/Path.swift:173` | `DisplayList` | `.viewValue` (default) | Otro: display list | M — D |
| 67 | `Layout/LazyVStack.swift:33` | Regla de contenido de `LazyVStack` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 68 | `Layout/LazyVStack.swift:45` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 69 | `Drawing/LinearGradient.swift:76` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 70 | `Drawing/RadialGradient.swift:40` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 71 | `Drawing/RadialGradient.swift:83` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |
| 72 | `Layout/LazyHStack.swift:33` | Regla de contenido de `LazyHStack` | `.viewValue` (default) | `viewValue` / contenido de vista | C — solo categoría representativa medida; V |
| 73 | `Layout/LazyHStack.swift:45` | `LayoutComputer` | `.viewValue` (default) | Otro: layout | M — L |

### Priority mismatches and observable effects

There are **15** mismatching rows under the scoped criteria above; the ten highest-priority rows are listed, with equivalent remaining rows grouped below:

1. `State.swift:41`: la pasada fría de array puede ejecutar `body` una vez de más en nativo; el motor la suprime desde el primer write igual (§35). Evidencia directa de tabla inicial de `ESCENARIO-OBSERVABLE-STATE.md`.
2. `GraphHost.swift:77`: environment raíz, diferencia fría posible al propagar un valor igual; el efecto visible sería una actualización omitida o extra en `body` (la dirección exacta requiere el escenario E).
3. `View+Modifiers.swift:181`: environment derivado tratado como `viewValue`; para cero de signo, el nativo environment caliente salta y `viewValue` medido ejecuta, posible reevaluación extra del hijo (inferencia hasta medir el camino derivado).
4. `GraphHost.swift:423`: vista raíz con `.equatableUnlessPOD`; ante composite no-POD Equatable puede diferir del recorrido por campos y de su pasada fría. Efecto posible: `body` de raíz omitido o ejecutado de más (inferencia).
5. `AnyView.swift:41`: misma divergencia condicional al reemplazar el contenido dinámico; puede ejecutar de más o cortar antes en frío (inferencia).
6. `TupleView.swift:68`: input de la tupla; misma condición para la vista agrupada.
7. `TupleView.swift:192`: hijo `v4`; misma condición en la frontera de un slot de tupla.
8. `TupleView.swift:203`: hijo `v0`; misma condición.
9. `TupleView.swift:206`: hijo `v1`; misma condición.
10. `TupleView.swift:219`: hijo `v0`; misma condición.

También quedan bajo la misma incompatibilidad condicional `TupleView.swift:222,226,242`, `View.swift:136/138` y `HStack.swift:75`. La evidencia R5 demuestra que los modos pueden diferir para el composite medido, pero no demuestra por sí sola una regresión en cada vista concreta; eso requiere V.

### Minimal scenarios for the 47 unmeasured rows and to confirm mismatches

Common format, following `ESCENARIO-OBSERVABLE-STATE.md`: an isolated minimal view, `body`/evaluation counter, three replacements in one process (cold/warm/warm), a real-change control, the same transaction, and `evals=` output; run the same fixture in SwiftUI 15.8.3 and the core host, without mixing other state or animations.

- **V — valores de vista y wrappers:** para cada familia de filas 4, 7, 12–18, 28, 43 y 53, usar una vista simple que almacene `Double` (`+0 → -0`), `Array` reconstruido igual, String largo con otro buffer y `Equatable` composite del R5; contar body al cruzar ForEach/condicional/AnyView/tupla/Optional/HStack/raíz. Esto confirma o descarta las 12 no coincidencias genéricas y cubre las filas 1–3 y 34,44,46,50,51,56,67,72.
- **S — pasada fría de State:** repetir exactamente `[Int]` reconstruido, String largo y los cuatro casos de `StateWritePolicyTests`; separar primer reemplazo de dos calientes y comparar conteos nativos/core. Cubre fila 5 y refina §35.
- **E — environment raíz y derivado:** cambiar un EnvironmentKey que contenga `Double`, Array y String iguales; leerlo desde una vista hija con y sin modifier que derive `ChildEnvironment`; registrar body del padre/hijo y actualizaciones frías/calientes. Cubre filas 27 y 37.
- **D — outputs de display list:** con una vista mínima de texto, color, imagen, forma, path y modifier visual, variar una propiedad equivalente y una distinta; contar regeneración del output y ejecución del consumidor. Cubre filas 8,10,19–21,23,26,30,32,49,55,60,62,64,66.
- **L — outputs de layout:** para `LayoutComputer` de cada familia de contenedores/figuras, repetir propuesta idéntica y una que cambie tamaño; contar resolución y generación de display list. Cubre filas 9,11,22,24,25,29,31,35,45,47,48,52,54,57–59,61,63,65,68–71,73.
- **P — preferencias:** cambiar `PreferenceKeys` y valores combinados, primero igual y luego distinto; contar combinación, propagación y body consumidor. Cubre filas 33 y 42.
- **H — valores internos del host:** mantener una vista fija y escribir `Time`, `Transaction`, `VersionSeed` (ambas), y `isHiddenForReuse` igual/distinto; contar actualización raíz y reglas dependientes. Cubre filas 6,36,38–41.

El recuento de filas del inventario da **11 coincide, 15 no coincide y 47 sin medir**. Los escenarios son propuestas; no se ejecutaron sondas, pruebas ni cambios de política en este bloque.

## 37. Observable measurements of wrappers and host/environment

Se midieron las familias prioritarias solicitadas con una copia temporal del arnés `tools/parity-AttributeGraph/Compare` en `/private/tmp/ag-priority-compare`. Se usó `NSHostingView` de SwiftUI nativo y contador de `body`; cada repetición creó un host nuevo y efectuó una escritura (tres hosts en frío/caliente/caliente a nivel de tipo/proceso). Se lanzó un proceso nuevo para cada familia/payload. La variante `environment-after-direct` midió primero el sitio directo y luego environment en el mismo proceso, también con hosts nuevos. No se ejecutó ni modificó el motor.

Entorno: macOS 15.8.3 (24H241), arm64; Xcode 26.3 (17C529), Swift 6.2.4. Build Release: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer SWIFT_MODULE_CACHE_PATH=/private/tmp/ag-priority-compare/modcache CLANG_MODULE_CACHE_PATH=/private/tmp/ag-priority-compare/modcache xcrun swift build --disable-sandbox -c release --package-path /private/tmp/ag-priority-compare --scratch-path /private/tmp/ag-priority-compare/scratch` (éxito; salida `/private/tmp/ag-priority-compare/build.log`). Plataforma: `sw_vers`, `uname -m`.

Después del build, la matriz se corrió con el ejecutable recién construido. El bucle fue:

```bash
probe=/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare
for payload in array negzero mixedeq; do
  for family in direct tuple anyview modifier overlay background padding root environment environment-after-direct; do
    "$probe" "$family" "$payload" > "/private/tmp/ag-priority-compare/${family}-${payload}.log"
  done
done
```

Conteos de `body` por escritura:

| Familia | `[Int]` reconstruido igual | `Double` +0 → -0 | `MixedEq<Double,String>` con cero de signo |
|---|---|---|---|
| Vista directa de control | 1/0/0 | 1/1/1 | 1/0/0 |
| `TupleView` (dos elementos) | 1/0/0 | 1/1/1 | 1/0/0 |
| `AnyView` | 0/0/0 | 1/1/1 | 0/0/0 |
| `ViewModifier` personalizado, contador del hijo | 1/0/0 | 1/1/1 | 1/0/0 |
| `overlay`, `background`, `padding` (cada uno) | 1/0/0 | 1/1/1 | 1/0/0 |
| Reemplazo de `GraphHost.rootView` | 1/0/0 | 1/0/0 | 1/0/0 |
| Environment en proceso aislado | 1/0/0 | 1/0/0 | 1/0/0 |
| Environment después de vista directa, mismo proceso | 0/0/0 | 1/0/0 | 1/0/0 |

`1/0/0` significa que el body se ejecutó en la primera actualización y se suprimió en las dos siguientes. En los modificadores estándar, `padding` se cambió de 1 a 2 al mismo tiempo que el payload, por lo que no se aisló el efecto de su parámetro. En el modificador personalizado, su contador propio permaneció en cero; solo se midió el body del hijo.

### Reading these results against the §36 inventory

- **Refina, no confirma universalmente, las filas `TupleView.swift:68, 192, 203, 206, 219, 222, 226, 242`:** el `TupleView` de dos elementos coincidió con el control directo en los tres payloads. Se reduce la prioridad de estas filas para esos casos; otras aridades/caminos siguen sin medir.
- **Sostiene una discrepancia observable candidata para `AnyView.swift:41`:** para Array y `MixedEq` el hijo no ejecutó body en la primera actualización dentro de `AnyView`, mientras que el control directo y `TupleView` sí lo ejecutaron. Para cero de signo los tres ejecutaron siempre. No se comparó aquí el motor local; el efecto divergente está observado en SwiftUI nativo entre esas construcciones y requiere repetir el fixture en el core para clasificar su paridad.
- **`ViewModifier` / `overlay` / `background` / `padding`:** los conteos del hijo siguieron el control en las muestras. No basta para cerrar las filas particulares del inventario: el contador del modificador personalizado no se activó y en padding cambiaron dos entradas a la vez.
- **`GraphHost.rootView`:** se observó 1/0/0 en los tres payloads. Como reemplazar la raíz incluye trabajo de host/reconstrucción, esta medición no identifica cuál política de comparación produce el conteo; fila 43 queda sin conclusión de política.
- **Environment (`GraphHost`):** en proceso aislado se observó 1/0/0 en los tres tipos; al ejecutar antes el sitio `viewValue`, el primer environment de Array pasó a 0/0/0. Es evidencia directa de sensibilidad a orden/calientamiento del proceso, consistente con el orden del arnés anterior (`viewValue` antes de `environment`), pero no identifica la comparación interna ni permite asignar una discrepancia fija a las filas 27/37.

### Next measurement

Prioridad 1: duplicar el mismo fixture en el host local para `AnyView` con Array y `MixedEq`, conservando exactamente el orden frío/caliente y el mismo proceso; registrar conteos del padre y del hijo por separado. Prioridad 2: aislar el setter de raíz de `GraphHost` y el input de environment con instrumentación de cada lado (escritura igual/distinta, primer acceso frío y dos calientes, procesos frescos y calentados). Para cerrar tuplas/modificadores, repetir con aridades de tupla representativas y contadores propios del modificador/layout, cambiando un solo campo cada vez. Estos escenarios son propuestas; no se ejecutaron comparaciones core en este bloque.

Los logs completos por caso permanecen en `/private/tmp/ag-priority-compare/{direct,tuple,anyview,modifier,overlay,background,padding,root,environment}*.log`; `environment-after-direct*.log` registra el control de orden. No se tocaron archivos de producción, no se ejecutaron suites y no se hizo commit.

## 38. Full fuzzer rerun at 4d4a7e8

Se reconstruyeron los fixtures nativo y motor desde `4d4a7e8b2c15332007e415b97c1f8928ee7f984c` y se ejecutó la campaña completa conservada de `GraphContinuationProbe`. Entorno registrado por `metadata-{debug,release}.json`: macOS 15.8.3 (24H241), arm64, Xcode 26.2 SDK, Swift 6.2.4. Cada fase de 40 operaciones cubre dos rangos (0 y 200000), 5000 semillas por rango, y ejecuta cada semilla en procesos aislados: 70.000 pares por configuración. El perfil largo cubre DEFAULT, 80 operaciones, rango 0, 10.000 semillas: 10.000 pares por configuración.

| Campaña | Configuración | Diferencias |
|---|---|---:|
| 40 ops, todas las fases | Debug | 60: VALUES 57, CACHED 3 |
| 40 ops, todas las fases | Release | 17: VALUES 14, CACHED 3 |
| 80 ops, DEFAULT | Debug | 2 |
| 80 ops, DEFAULT | Release | 2 |

En ambas configuraciones de 40 operaciones, `DEFAULT`, `INDIRECT`, `RESUMABLE`, `CANCEL` y `ALL` tuvieron cero diferencias. Las semillas divergentes de `VALUES` fueron:

- Debug, rango 0: `53, 136, 237, 264, 501, 1164, 1234, 1306, 1390, 1548, 1706, 2062, 2170, 2231, 2308, 2359, 2364, 2577, 2633, 2846, 2957, 3016, 3067, 3120, 3122, 3454, 3619, 3779, 3866, 4070, 4391, 4447, 4469, 4608, 4824, 4840` (36).
- Debug, rango 200000: `200168, 200208, 200761, 201174, 201840, 202368, 202386, 202476, 203189, 203323, 203561, 203641, 203739, 203796, 203957, 203965, 204173, 204310, 204361, 204757, 204765` (21).
- Release, rango 0: `53, 264, 1234, 1306, 2062, 2577, 3067, 3120, 3454, 4447, 4469, 4840` (12).
- Release, rango 200000: `203561, 204173` (2).

En `CACHED`, Debug y Release reprodujeron las mismas semillas conocidas: `1164`, `203605`, `203892`. El perfil de 80 operaciones reprodujo `4863` y `6786` en Debug y Release. Estas cifras cuentan trazas diferentes, no necesariamente fallos de valor: para clasificar cada una hay que inspeccionar sus archivos de traza.

Comandos ejecutados desde la raíz del SDK:

```bash
python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-fuzzer-4d4a7e8/debug --configuration debug
python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-fuzzer-4d4a7e8/release --configuration release
python3 tools/GraphContinuationProbe/compare.py --native /private/tmp/ag-fuzzer-4d4a7e8/debug/native-debug --own /private/tmp/ag-fuzzer-4d4a7e8/debug/own/arm64-apple-macosx/debug/Probe --output /private/tmp/ag-fuzzer-4d4a7e8/results-debug
python3 tools/GraphContinuationProbe/compare.py --native /private/tmp/ag-fuzzer-4d4a7e8/release/native-release --own /private/tmp/ag-fuzzer-4d4a7e8/release/own/arm64-apple-macosx/release/Probe --output /private/tmp/ag-fuzzer-4d4a7e8/results-release
python3 tools/GraphContinuationProbe/compare.py --native /private/tmp/ag-fuzzer-4d4a7e8/debug/native-debug --own /private/tmp/ag-fuzzer-4d4a7e8/debug/own/arm64-apple-macosx/debug/Probe --output /private/tmp/ag-fuzzer-4d4a7e8/results-80-debug --phases DEFAULT --ops 80 --starts 0 --count 10000
python3 tools/GraphContinuationProbe/compare.py --native /private/tmp/ag-fuzzer-4d4a7e8/release/native-release --own /private/tmp/ag-fuzzer-4d4a7e8/release/own/arm64-apple-macosx/release/Probe --output /private/tmp/ag-fuzzer-4d4a7e8/results-80-release --phases DEFAULT --ops 80 --starts 0 --count 10000
```

Los logs, `summary.json`, binarios y metadatos se conservaron bajo `/private/tmp/ag-fuzzer-4d4a7e8/`. No se ejecutó `control_differences.py`; por ello esta campaña establece diferencias actuales frente al nativo, pero no clasifica cuáles son regresiones nuevas respecto a una base previa.

## 39. Initial model of the cold pass for `@State` writes

The native probe `/private/tmp/ag-state-repeat` was run six times: three processes with `array` and three with `string`. Commands: `/private/tmp/ag-state-repeat array` and `/private/tmp/ag-state-repeat string`. On macOS 15.8.3 (24H241), arm64, all six runs reported `body deltas: [1, 0, 0]`: the first equal write of a rebuilt Array/String causes one extra pass; the next two do not. Section 26 documents that `StoredLocationBase`'s setter calls `compareValues` with options `0x103` and that `fetchLayoutsSynchronously` (`0x200`) is not set.

In the AttributeGraph 15.8.3 binary, disassembly of `LayoutDescriptor::fetch` (`0x1b1a62c20`) checks the synchronous-fetch flag. When no descriptor is ready and synchronous fetching is not requested, it takes the asynchronous preparation path and returns without a descriptor; `LayoutDescriptor::compare` (`0x1b1a60dfc`) sends the null-descriptor case to `compare_bytes_top_level` (`0x1b1a60f28`). Read command: `xcrun llvm-objdump --macho --disassemble --symbolize-operands --no-show-raw-insn tools/parity-AttributeGraph/macos-15.8.3-binario/AttributeGraph`, filtered for `LayoutDescriptor::fetch` and `LayoutDescriptor::compare`. This supports the byte-comparison fallback. Linking that path to the first observed write is an inference based on `StoredLocationBase.set` calling `compareValues` with `0x103`, not a dynamic capture of the descriptor at that instant.

`CompareValuesTests.stateComparisonFallsBackToBytesUntilLayoutIsReady` was added first. Before implementation, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-red --filter CompareValuesTests/stateComparisonFallsBackToBytesUntilLayoutIsReady` failed at its first assertion: the engine returned `true` where the test expected a cold byte-comparison fallback. The change adds `ComparisonLayoutCache` and limits the fallback to non-POD mode-3 comparisons with `copyOnWrite`; the first query without the synchronous bit compares bytes and marks the type ready for later queries. With `fetchLayoutsSynchronously` (`0x200`), the first query uses `==` directly. The `.bitwise` and `Attribute(value:)` paths were unchanged.

Verification after the change:

- AttributeGraph: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-green --filter CompareValuesTests` — **8 tests passed**.
- AttributeGraph Release: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-release --filter CompareValuesTests` — **8 tests passed**.
- Full AttributeGraph suite: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-full` — **897 tests across 146 suites passed**.
- SwiftUICore: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-cold-layout-full` — **471 tests across 124 suites; 2 known issues remain** in `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` (`nodeCount` 12 vs. 9 and `liveSubgraphCount` 6 vs. 3). `StateWritePolicyTests` passed and allows Array/String to be cold or already warm.
- SwiftUICore Release: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release --disable-sandbox --scratch-path /private/tmp/sagcore-state-cold-release --filter StateWritePolicyTests` — **1 test passed**. The same test also passed in Debug with `/private/tmp/sagcore-state-cold-hot-v2`.

**Scope and limitation:** this code does not build descriptors in the background; it deterministically models the observed cold/warm behavior with one miss per type followed by hits. The core test allows Array/String to already be warm at the start because test order can prewarm a global type. It does not yet integrate shared warming across all policies (`viewValue`, environment, and other comparators), nor show that all non-POD types follow the same pattern. This is therefore an initial model of the `@State` `0x103` path, not a complete reproduction of the native cache. Combining `@State` with prewarming from another site still needs a test and, if supported by evidence, readiness integration across the other paths.

## 40. Cross-warming between `viewValue`, environment, and `@State`

Only the temporary harness copy at `/private/tmp/ag-priority-compare/Sources/Compare/main.swift` was extended, running three hosts in this order: `@State` control, direct view (`viewValue`) followed by `@State`, then environment followed by `@State`. A rebuilt `[Int]` with equal contents was used; each row ran in a fresh process to isolate caches.

**Apple AttributeGraph, macOS 15.8.3 (24H241), arm64:**

| Order | `body` count after equal writes |
|---|---|
| Isolated `@State` | `1/0/0` |
| Direct view → `@State` | view `1/0/0`; `@State` `1/0/0` |
| environment → `@State` | environment `1/0/0`; `@State` `0/0/0` |

Commands: `/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare state array`, `/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare state-after-direct array`, and `/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare state-after-environment array`. Logs: `/private/tmp/ag-priority-compare/state-cross-{state,direct,environment}-array.log`. The observation shows that a direct view does not prewarm the measured `@State` path, while environment does for this payload.

**Current engine:** a temporary executable probe at `/private/tmp/ag-cross-policy-probe` first prewarmed an input using `.viewValue` or `.environment`, then called `compareValues(..., options: 0x103)` twice for the same type. Command: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift run -c release --disable-sandbox --package-path /private/tmp/ag-cross-policy-probe --scratch-path /private/tmp/ag-cross-policy-probe/scratch`. Output: `after viewValue: false true` and `after environment: false true`. Neither comparator marks the cache used later by `@State` as ready; the first `0x103` comparison still falls back to bytes.

Code inspection explains the result: `ComparisonLayoutCache` is consulted only by `compareValues(_:_:options:)` for mode 3 with `.copyOnWrite`; `ValueComparator.make(.viewValue)` uses a plan, and `.environment` uses `bitwiseEqual || byState` without consulting that cache. Thus, the current model matches native for Array in `viewValue → @State`, but differs for `environment → @State`: the engine would retain the cold `1/0/0` pass, while native measured `0/0/0` for `@State` after environment. This engine count is inferred from the cache probe (`false true`) and `StoredLocation.applyWrite`; this probe did not run a complete SwiftUICore host.

**Next correction to test, not yet applied:** integrate environment-path prewarming with the same per-type readiness queried by `@State`, while preserving the cold pass environment itself shows when starting cold. This warming should not be extended to `.viewValue` for Array, because native measurement of `direct view → @State` kept the `@State` write cold. No production code was changed and no suites were run in this block.

## 41. Environment update starts asynchronous warming for `@State<[Int]>`

Native macOS 15.8.3 (arm64) binaries were used to compare the `env-update` and `env-no-update` variants. Both use the same `RootEnvUpdate`, `EnvReader`, and `StateReader` setup, initial wait, and layout; `env-no-update` keeps `gen = 0` and does not change `EnvironmentValues`. `env-update` changes the environment before writing to `@State`. The temporary probe and runner are at `/Users/erhusoft/.gemini/antigravity/brain/6ba3526e-4514-427c-9e72-61decd9ddad8/scratch/env_state_probe2.swift` and `run_ab_randomized.py`.

The matrix without LLDB ran 100 fresh processes for each variant/pause combination: `python3 run_ab_randomized.py` (1,200 processes total, randomized order, seed 42). The probe was compiled with `swiftc -O env_state_probe2.swift -o env_state_probe2 -framework SwiftUI -framework AppKit`. Pauses from 0.25 to 2 ms are implemented by converting milliseconds to microseconds and calling `usleep`; at 0 ms, `usleep` is not called. The `no-parent-array` and `with-parent-array` edge controls each ran in five fresh processes. A separate LLDB control also ran two fresh processes per variant at 0 ms; those counts are not mixed with the non-debugger matrix.

In the matrix without LLDB, `STATE_COUNTS[0]` is an **indirect indicator** of the first cold comparison: `1` means the state body ran on the first write; `0` means it did not. The descriptor was not read directly in these processes.

| Pausa | `env-update`: frío indirecto | `env-update`: caliente indirecto | `env-no-update`: frío indirecto | `env-no-update`: caliente indirecto |
|---:|---:|---:|---:|---:|
| 0 ms | 36/100 (36%) | 64/100 (64%) | 100/100 (100%) | 0/100 (0%) |
| 0,25 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 0,5 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 0,75 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 1 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 2 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |

`ENV_BODY` was 1 in 100/100 `env-update` processes and 0 in 100/100 `env-no-update` processes; all exited with code 0. In edge controls, `no-parent-array` was cold in 5/5 (`STATE_COUNTS=[1,0,0]`) and `with-parent-array` was warm in 5/5 (`[0,0,0]`), consistent with the synchronous warming from layout traversal observed in §40.

### Dynamic evidence under LLDB

In both `env-update` processes, `EnvironmentBox.update` (`0x1e7694e80`) called `_AGCompareValues` with `x2=0x20fe883a8` and `w3=0x103`; `TypeDescriptorCache::fetch` (`0x1b1a62c90`) queried `key=0x20fe883ab`, `HeapMode=0`, and returned `desc=0` (a miss that leaves the entry pending). The first `@State` write queried the same key and still found `desc=0` under debugger overhead. In both `env-no-update` processes, there was no prior fetch from `EnvironmentBox.update`; `@State` made its own miss. LLDB confirms the request origin, but changes queue timing, so its timing results do not represent the native matrix without a debugger.

### Conclusion and scope

For this `[Int]` fixture, a real environment update starts asynchronous preparation of the shared descriptor later queried by `@State`. Without an update, waiting the same interval did not warm the type in 600/600 processes. With an update, the `@State` indicator was warm in 500/500 processes for pauses of 0.25–2 ms; at 0 ms, a race was observed: 36/100 cold and 64/100 warm. This supports the result depending on when `TypeDescriptorCache::drain_queue` finishes.

The dynamic origin of the request is supported by the LLDB backtrace from `EnvironmentBox.update` to the fetch. In runs without LLDB, cold/warm status was inferred from the `body` counter; rates reflect 100 repetitions per cell on that machine and do not establish a universal timing threshold. This finding is limited to `[Int]` and this environment path; other types were not measured. No engine files were changed and no suites were run.

## 42. Diagnosis of the 47 divergent `VALUES` seeds (2026-12-01)

On the post-blocks A+B+C state (`AttributeGraph` `gpt/continuacion` `4d4a7e8` plus local changes), the 46 `VALUES` differences in Debug and 14 in Release from `/private/tmp/ag-fuzzer-abc/` represent **47 unique seeds**. All are `counter_only` in `val_rd` (`final_val_same = true`): **24 are `Double`** (`0.0/-0.0` in 20 and `nan/nan` in 4: `3016, 3866, 203590, 204173`) and **23 are `[Int]`** (`[1,2]` or `[1,2,3]`). All use inputs created with `Attribute(value:)`.

- **Isolated rerun (`FUZZ_COUNT=1`):** Debug `44/47`, Release `19/47` (results vary across fresh processes).
- **Historical blocks (`FUZZ_COUNT=250`, 26 blocks in `/tmp/verify_values/results_ac.json`):** Debug **`47/47`** (all persist); Release **`28/47`** (**24/24 `Double`** plus **4/23 `[Int]`**: `1164, 2231, 2359, 4447`; the other 19 `[Int]` cases match in Release `-O` because repeated literals in `GraphFuzzerExt.swift:424` share an immortal buffer).
- **External prewarm probe (`/tmp/verify_values/prewarm_probe`, native AttributeGraph 15.8.3, without editing `GraphContinuationProbe`):**
  - `cold-dbl`: `0.0 → -0.0` gives `ec=2`; `warm-same-dbl-0x103` (`compareValues(..., 0x103)` plus 50 ms): `0.0 → -0.0` gives `ec=1`, and `nan → nan` adds `+1`; `warm-other-arr-test-dbl`: `ec=2`.
  - `cold-arr`: fresh `[1,2]` gives `ec=2`; `warm-same-arr-0x103`: `ec=1`; `warm-other-dbl-test-arr`: `ec=2`.
- **Reclassification:** native `Attribute(value:)` (`External<T>`, `0x80000103`) is not permanently `.bitwise`, as modeled in `4d4a7e8`; it compares by bytes when cold and switches to `Equatable.==` when warm. The 47 `VALUES` divergences are **not graph-algorithm differences**; they occur exactly when the native descriptor warms while the engine remains `.bitwise`. No production code, tests, or corpus were modified.

## 43. `Attribute(value:)` returns to `equatableAlways` after the VALUES matrix (2026-12-01)

Section 42 identifies the 47 counter divergences as a consequence of keeping the engine permanently `.bitwise` while native transitions from byte comparison when cold to `Equatable.==` once the descriptor is ready. To choose the policy, the isolated change from `.bitwise` to `.equatableAlways` for `Attribute(value:)` was tested in a temporary copy of `AttributeGraph`.

In that copy, all 219 unique persistent seeds matched native with `AG_ASYNC_LAYOUTS=0` in Debug and Release. In the 10,000-operation `VALUES` campaign, `.equatableAlways` produced zero differences against that deterministic configuration. Against native's normal behavior (`FUZZ_COUNT=1`), 177 differences remained in Debug and 177 in Release; all were `ec-only`, with no value, structure, or termination differences. The full suite in the temporary copy passed 899/899 tests in Debug and 898/898 in Release; `HotReadPerformanceTests` passed the Release threshold in all four reported measurements. Normal results remain subject to when the native asynchronous queue finishes.

Based on this evidence, `Attribute(value:)` was changed to `.equatableAlways`. The comparison now matches the configured native mode (`0x103`); the current engine does not reproduce the native asynchronous cache's cold-to-warm descriptor transition. Therefore, this change does not close the `ec-only` differences in the normal campaign; they require separate characterization.

**Verification on the actual checkout (`gpt/continuacion`, with existing local changes):** `AppleCreationAPITests.aValueAttributeUsesEquatableAlwaysForWrites` was added first and confirmed to fail before the change (`0.0 → -0.0` incremented the version and replaced the value). After the change, that focused test together with `AppleCreationAPITests`, `EquatableAlwaysTests`, and `CompareValuesTests` passed: **26/26 in Debug and 26/26 in Release**. The full suite passed **900/900 in Debug**. The full Release suite recorded two timing-threshold failures under load (`IndirectRedirectPerformanceTests`: 248.39 ms vs. 200 ms; `MultiThreadContextPerformanceTests`: 1246.11 ms vs. 200 ms). Isolated reruns of those two suites together with `HotReadPerformanceTests` passed **4/4 tests**, with 75.08 ms for redirects, 53.05 ms for concurrency, and hot reads of 142.42/145.29 ms. The implementation was not changed to hide or relax these thresholds.

The 10,000-operation fuzzer and the 219 seeds ran in the temporary copy with exactly the same policy change; they were not rebuilt from this checkout. Their results are retained above as experimental evidence. A campaign from the current checkout remains a follow-up verification if updated fuzzer artifacts are needed.
