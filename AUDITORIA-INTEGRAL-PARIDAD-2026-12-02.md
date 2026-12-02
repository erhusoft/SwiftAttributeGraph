# Auditoría integral de paridad — `AttributeGraph` (base `b72edf9`) vs. `AttributeGraph.framework` macOS 15.8.3 (`24H241`, arm64)

> La auditoría se realizó inicialmente sobre `b72edf9`. El seguimiento de abajo registra las correcciones verificadas hasta `384f8c0`; el resto del informe conserva la evidencia y clasificación de la auditoría original.

## Seguimiento de correcciones — 2026-12-02

| Hallazgo de la auditoría | Estado actual | Evidencia |
|---|---|---|
| `Graph.addInput` entre contextos de `g1` y `g2 = Graph(shared: g1)` | **Corregido** en `e3b0a63` (`fix: align addInput across shared graphs`). | Sonda diferencial: cinco escenarios compartidos coincidieron con el nativo en Debug. Suites completas: 925/925 Debug y 924/924 Release; árbol limpio tras el commit. |
| `changedValue` con opción `rawValue: 4`, incluidos `Attribute`, `RuleContext`, `AnyRuleContext` y lectura externa de regla sucia | **Corregido** en `390f5b9` (`fix: align changedValue with native semantics`). | Sondas diferenciales coincidieron en Debug y Release; suites completas: 929/929 Debug y 928/928 Release. |
| `RuleContext(attribute:).update(body:)` y `AnyRuleContext.update(body:)` fuera de una actualización activa | **Corregido y committeado** en `146b4d0` (`fix: align scoped RuleContext updates`). | Sonda nativa y local idéntica en Debug/Release; pruebas focalizadas 21/21; suite completa combinada tras ambas correcciones: 938/938 Debug y 937/937 Release. Se preserva el rechazo de `outputValue()` si el nodo no está evaluando su valor. |
| `Attribute.prefetchValue()` con deadline vencido | **Corregido y committeado** en `0d5f53c` (`fix: honor graph deadlines when prefetching`). | Cuatro escenarios de sonda coincidieron con el nativo en Debug/Release; `PrefetchValueTests|DeadlineTests` 10/10; suites completas combinadas: 938/938 Debug y 937/937 Release. |
| `setNeedsUpdate()` y callbacks después de invalidar `Graph` | **Corregido y committeado** en `e41b2e2` (`fix: guard invalid graph context operations`). | Tres sondas directas coincidieron con el nativo en Debug/Release; suites completas: 946/946 Debug y 945/945 Release. |
| Asignar un subgrafo invalidado a `Subgraph.current` | **Corregido y committeado** en `384f8c0` (`fix: clear invalid subgraph from current context`). | Cinco escenarios diferenciales coincidieron en Debug/Release; suites completas: 950/950 Debug y 949/949 Release. |
| `addInput` con destino indirecto | **Pendiente separado**. | El nativo rechaza el destino indirecto; el motor todavía lo acepta. No se incluyó en el commit `e3b0a63`. |

Los resultados anteriores corresponden a pruebas secuenciales con `--no-parallel`. La sonda de `addInput` fue Debug solamente; sus pruebas unitarias pasaron en Debug y Release. Para `RuleContext.update` y `prefetchValue`, las sondas diferenciales corrieron en Debug y Release. Las suites completas de cada etapa incluyen los cambios previos ya committeados y la corrección de esa etapa.

## 1. Resumen ejecutivo

### Estado inicial y binario de referencia verificado
- **Repositorio auditado:** `/Users/erhusoft/Frameworks Swift/AttributeGraph` en rama `master`, `HEAD b72edf9`, árbol de trabajo limpio (`git status --short` vacío).
- **Binario nativo verificado en Ghidra MCP:** `AttributeGraph` (`tools/parity-AttributeGraph/macos-15.8.3-binario/AttributeGraph`), Mach-O `AARCH64:LE:64:AppleSilicon`, base `0x1b1a44000` (`0x1b1a44000..0x1fee132ff`), 2079 funciones, 186 externas, SHA-256 `19ca9b76ec1b78c3f6fe45db10a2b9b6fba768a81b32123a50a60eed6fd7153a`.

### Qué está demostrado y si quedan huecos de alta prioridad
- **Núcleo reactivo bien respaldado:** La creación estándar de inputs/reglas, evaluación perezosa iterativa, propagación dirty, `valueState` (25/8/89), subgrafos (ciclo de vida, `Graph(shared:)`, invalidación diferida, observadores, `intersects`/`forEach`/`update(flags:)`), `withMainThreadHandler`, cancelación básica y comparación síncrona de valores (`AG_ASYNC_LAYOUTS=0`: **0/10 000** diferencias en `VALUES` en Debug y Release en [classification-summary.json](file:///Users/erhusoft/Frameworks%20Swift/tools/GraphContinuationProbe/Results/CurrentMaster-2026-12-01/classification-summary.json)) cuentan con evidencia diferencial sólida (oráculo, matrices y fuzzer de 140 000+ pares).
- **Hallazgos reales de la auditoría original (sonda diferencial aislada en `/private/tmp/ag-parity-audit-probe`, macOS 15.8.3):** Los puntos 1–4 se corrigieron después; consulta «Seguimiento de correcciones» para ver sus commits y evidencia.
  1. **Alta prioridad (`Graph(shared:)`; corregido en `e3b0a63`):** `addInput` entre atributos de contextos compartidos funcionaba en nativo y abortaba en el motor original. El motor ya permite el caso y conserva el rechazo entre grafos independientes; cinco escenarios coincidieron con el oráculo nativo.
  2. **Alta prioridad (`RuleContext`; corregido en `146b4d0`):** originalmente `RuleContext(attribute:).update(body:)` fuera de una actualización no instalaba `ThreadLocalGraph` ni frame. Ahora el motor instala el contexto y contadores que observa el nativo, conservando el rechazo de `outputValue()` cuando el nodo no está evaluando su valor. El contrato nativo de `RuleContext.attribute.set` sigue sin verificarse diferencialmente.
  3. **Alta prioridad (`AGValueOptions` / lecturas sin arista; corregido en `390f5b9`):** originalmente `changedValue(options: .init(rawValue: 4))` difería del nativo. La lógica común ya fue alineada y verificada con sondas diferenciales.
  4. **Alta prioridad (`Deadline` / `prefetchValue`; corregido en `0d5f53c`):** el nativo omite la evaluación cuando el deadline venció. El motor ahora comprueba el deadline antes de actualizar y coincide con el nativo en los casos medidos.
  5. **Media-alta prioridad (invalidación de `Graph`; corregido en `e41b2e2`):** `setNeedsUpdate()`, `setUpdateCallback(_:)`/`onUpdate(_:)` y `setInvalidationCallback(_:)`/`onInvalidation(_:)` tras `g.invalidate()` abortan en nativo (`rc=134`, `AG::precondition_failure("invalidated graph")`). Confirmado por sondas directas en Debug y Release para las 3 APIs y corregido en `e41b2e2` ([GraphContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphContext.swift#L54-L83)).
  6. **Media prioridad (`Subgraph.current`; corregido en `384f8c0`):** asignar un subgrafo ya invalidado a `Subgraph.current = dead` limpia a `nil` en nativo (`rc=0`, `_AGSubgraphSetCurrent` `0x1b1a667ec` lee `[ref + 0x10] == 0` y lo escribe en el TLS). Confirmado en 5 escenarios diferenciales Debug/Release y corregido en [Subgraph+Current.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph+Current.swift#L27-L37).
  7. **Media prioridad (`IndirectAttribute` / validación / `updateValue`):** `validate()`/`verify(type:)` sobre un indirecto retorna sin abortar en nativo (`rc=0`), pero aborta en el motor ([Attribute+Verify.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+Verify.swift#L7)); inversamente, `updateValue()` sobre un indirecto aborta en nativo (`rc=134`), pero ejecuta en el motor (`rc=0`, [Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift#L364-L372)). Además, en [IndirectAttribute.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/IndirectAttribute.swift#L34-L89) los setters de `source`, `dependency`, `value` y `wrappedValue` son `mutating` en vez de `nonmutating`, y el miembro `projectedValue` existe pero la propiedad pública `attribute` no existe en el `IndirectAttribute` nativo.

---

## 2. Mapa de llamadas y conexiones por subsistema

Cada subsistema enlaza la ruta Swift del motor con la cadena nativa verificada en Ghidra (`símbolo @ dirección` + XREFs reales).

### 2.1 Creación de atributos
- **Nativo (Ghidra XREFs):**
  - `AttributeGraph::Attribute::$init` (`0x1b1a7508c`) → `_AGGraphCreateAttribute` (`0x1b1a6ccc4`) → `AG::Graph::add_attribute` (`0x1b1a54840`).
  - `_AGGraphCreateIndirectAttribute` (`0x1b1a6d160`) / `_AGGraphCreateIndirectAttribute2` (`0x1b1a6d1c0`) → `AG::Graph::add_indirect_attribute`.
  - `_AGGraphCreateOffsetAttribute` (`0x1b1a6d070`, llamado desde `AGAttribute.unsafeOffset` `0x1b1a75250`) / `_AGGraphCreateOffsetAttribute2` (`0x1b1a6d158`) → `create_offset_attribute` (`0x1b1a6d07c`) → `AG::Graph::add_indirect_attribute` (si `offset==0` con tamaño igual a fuente indirecta devuelve `this` sin crear nodo).
- **Motor:**
  - `Attribute(value:)` / `Attribute(_:)` ([Attribute+AppleCreation.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift)) → `Graph.makeInput` / `Graph.makeRule` / `Graph.makeStatefulRule` ([Graph.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift)) → `allocate(_:state:)` → `NodeTable` + `SubgraphTable`.
  - `IndirectAttribute(source:)` ([IndirectAttribute.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/IndirectAttribute.swift)) → `Attribute.createIndirect()` ([Attribute+CreateIndirect.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+CreateIndirect.swift)) → `Graph.makeIndirect`.

### 2.2 Lectura y escritura de valores
- **Nativo (Ghidra XREFs):**
  - 17 llamadores Swift (`Attribute.modify_value` `0x1b1a756c8`, `valueAndFlags` `0x1b1a7582c`, `changedValue` `0x1b1a758a4`, `IndirectAttribute.modify_value` `0x1b1a79434`, `Focus.get_value` `0x1b1a7c32c`, `Map.get_value` `0x1b1a7c5e0`, `OptionalAttribute` `0x1b1a7d140`/`0x1b1a7d2fc`, `_AGGraphGetInputValue` `0x1b1a6d834`) → `_AGGraphGetValue` (`0x1b1a6da84`):
    - Si `(options >> 2 & 1) == 0` y hay `UpdateStack` activo (bit 0 de TLS limpio): busca entrada inline o vía `AG::Graph::index_of_input_slow` (`0x1b1a5656c`), o cae en `AG::Graph::input_value_ref_slow` (`0x1b1a56e54`) → `AG::Graph::update_attribute` (`0x1b1a4edf0`) + `AG::Graph::add_input` (`0x1b1a560d0`). Si `(options & 2) != 0` y el nodo fuente requiere hilo principal, escribe bit `0x2` (`requiresMainThread`) en `out_flags` (`*param_7 |= 2`).
    - Si `(options >> 2 & 1) != 0` o no hay actualización activa: llama a `AG::Graph::value_ref` (`0x1b1a566a0`) → `AG::Graph::update_attribute` (`0x1b1a4edf0`) / `AG::AttributeID::resolve_slow` (`0x1b1a66410`), devolviendo `out_flags = 0`.
  - `_AGGraphGetWeakValue` (`0x1b1a6dd60`) → verifica `raw_page_seed` (`0x1b1a49b74`) → mismo bifurcador `input_value_ref_slow` / `value_ref`.
  - `_AGGraphSetValue` (`0x1b1a6e1d4`) → `AG::Graph::value_set` (`0x1b1a56d78`) → `AG::Graph::value_set_internal` (`0x1b1a54bb4`) → si cambia, `AG::Graph::propagate_dirty` (`0x1b1a4d86c`).
  - `_AGGraphGetOutputValue` (`0x1b1a6e75c`) → `AG::Graph::output_value_ref`; `_AGGraphSetOutputValue` (`0x1b1a6e26c`); `_AGGraphGetValueState` (`0x1b1a6e154`) → `AG::Graph::value_state` (`0x1b1a568a0`).
- **Motor:**
  - `Attribute.value` / `changedValue` ([Attribute+ChangedValue.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+ChangedValue.swift)) / `valueAndFlags` ([Attribute+ValueAndFlags.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+ValueAndFlags.swift)) → `Graph.value(of:options:)` / `beginRuleRead` / `finishRead` ([Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift)).
  - `Graph.setValue(_:for:)` ([Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift)) → `NodeBox.store` → `propagateDirty`.
  - `Graph.outputValue()` / `Graph.setOutputValue(_:)` ([Graph+OutputValue.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+OutputValue.swift)).
  - `Graph.valueStateImpl(of:)` ([Graph+ValueState.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+ValueState.swift)).

### 2.3 Dependencias (`addInput`, `registerDependency`, `anyInputsChanged`)
- **Nativo (Ghidra XREFs):**
  - `AGAttribute.addInput` (`0x1b1a752b8`) / `Attribute.addInput` (`0x1b1a761cc`/`0x1b1a761e4`) → `_AGGraphAddInput` (`0x1b1a6d5fc`): exige `param_1` directo (`(param_1 & 3) == 0`) y **mismo `AG::Graph*`** (`*(Graph**)(sg1+0x28) == *(Graph**)(sg2+0x28)`) → `AG::Graph::add_input` (`0x1b1a560d0`), que compara `Context*` (`sg+0x30`) y si difieren marca `hasCrossContextInput` (`pbVar1[7] |= 4`).
  - `_AGGraphRegisterDependency` (`0x1b1a6dcf8`) → `AG::Graph::input_value_add` (`0x1b1a572f8`).
  - `_AGGraphAnyInputsChanged` (`0x1b1a6e7bc`) → `AG::Graph::any_inputs_changed`.
- **Motor:**
  - `Attribute.addInput` ([Attribute+AppleNames.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Identity/Attribute+AppleNames.swift#L37-L42)) → `Graph.addInput` ([Graph+AddInput.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+AddInput.swift#L10-L37)) → `recordRead(of:by:)`. **Discrepancia confirmada:** exige igualdad de `subgraphs.context` en líneas 19-22, bloqueando contextos compartidos del mismo grafo.
  - `Graph.registerDependency(on:)` ([Graph+RegisterDependency.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+RegisterDependency.swift)) → `recordRead`.
  - `RuleContext.anyInputsChanged(excluding:)` ([RuleContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/RuleContext.swift#L90-L92)) → `Graph.anyInputChanged`.

### 2.4 Actualización (`update_attribute`, `updateValue`, `prefetchValue`, `withUpdate`, `withoutUpdate`)
- **Nativo (Ghidra XREFs):**
  - `AG::Graph::update_attribute` (`0x1b1a4edf0`, 8 llamadores: `value_ref`, `input_value_ref_slow` ×3, `resolve_slow`, `_AGGraphUpdateValue`, `_AGGraphPrefetchValue`, `AG::Subgraph::update`) → `thread_is_updating` (`0x1b1a53194`), `call_update` (`0x1b1a54130`), `UpdateStack::update` (`0x1b1a4e51c`), `call_main_handler` (`0x1b1a54190`), `UpdateStack::push_slow` (`0x1b1a4e320`).
  - `_AGGraphUpdateValue` (`0x1b1a6dff8`): exige atributo directo (`(param_1 & 3) == 0`) → `update_attribute(..., flags=0)`.
  - `_AGGraphPrefetchValue` (`0x1b1a6e090`): resuelve indirectos con `resolve_slow(..., 2)`, comprueba `deadline == -1 || !passed_deadline_slow(this)` (`0x1b1a54224`) → `update_attribute(..., flags=6)`.
  - `_AGGraphWithUpdate` (`0x1b1a6ca0c`, llamado por `RuleContext.update` `0x1b1a7bf20` y `AnyRuleContext.update` `0x1b1a7b5d8`) → si `attr == .nil` (`2`) actúa como `withoutUpdate`; si no, exige directo → `AG::Graph::with_update` (`0x1b1a4f278`), que instala un `UpdateStack` scoped en TLS.
  - `_AGGraphWithoutUpdate` (`0x1b1a6c95c`) y `_AGGraphClearUpdate` (`0x1b1a6c9c4`) / `_AGGraphSetUpdate` (`0x1b1a6c9f4`): manipulan el bit 0 del puntero `UpdateStack*` en TLS (`tpidrro_el0 + _current_update_key*8`).
- **Motor:**
  - `Graph.update(_:)` / `Graph.updateValue(of:)` / `Graph.withoutUpdate` / `Graph.clearUpdate` / `Graph.setUpdate` ([Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift)) y `Graph+ResumableUpdate.swift` (pila explícita `frames` sin recursividad nativa).
  - `Attribute.prefetchValue()` ([Attribute+PrefetchValue.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+PrefetchValue.swift)) comprueba `graph.hasDeadlinePassed` y omite la actualización si el plazo venció; de lo contrario delega en `graph.updateValue(of:)`.
  - `RuleContext.update(body:)` instala un frame de actualización en TLS y restaura el contexto al salir ([RuleContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/RuleContext.swift#L103-L108); commit `146b4d0`).

### 2.5 Propagación dirty, invalidación de valores y mutación de cuerpo
- **Nativo (Ghidra XREFs):**
  - `AG::Graph::propagate_dirty` (`0x1b1a4d86c`, llamado desde `value_set` `0x1b1a56d78`, `indirect_attribute_set` `0x1b1a55ad8`, `indirect_attribute_reset` `0x1b1a55cc0`, `value_mark` `0x1b1a56b54`, etc.).
  - `_AGGraphInvalidateValue` (`0x1b1a6d70c`) → `AG::Graph::value_mark` (`0x1b1a56b54`); `_AGGraphInvalidateAllValues` (`0x1b1a6d6dc`).
  - `_AGGraphMutateAttribute` (`0x1b1a6d4b8`, llamado por `AGAttribute.mutateBody` `0x1b1a75320` y `Attribute.mutateBody` `0x1b1a762f0`) → `AG::Graph::attribute_modify` (`0x1b1a5571c`).
- **Motor:**
  - `Graph.propagateDirty` ([Graph+Propagation.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Propagation.swift)), `invalidateValue` / `invalidateAllValues` / `mutateBody` ([Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift)).

### 2.6 Subgrafos (jerarquía, flags, `forEach`, `update`, `current`)
- **Nativo (Ghidra XREFs):**
  - `_AGSubgraphCreate` (`0x1b1a66708`) → `_AGSubgraphCreate2` (`0x1b1a66718`) → `AG::Subgraph::Subgraph` (`0x1b1a5b430`).
  - `_AGSubgraphAddChild` (`0x1b1a66948`) → `_AGSubgraphAddChild2` (`0x1b1a66950`, ignora hijo inválido) → `AG::Subgraph::add_child` (`0x1b1a5c880`); `_AGSubgraphRemoveChild` (`0x1b1a66984`); `_AGSubgraphGetParentCount` (`0x1b1a66a7c`, devuelve 0 en inválido); `_AGSubgraphGetParent` (`0x1b1a66aac`); `_AGSubgraphGetChildCount` (`0x1b1a669bc`); `_AGSubgraphGetChild` (`0x1b1a669dc`).
  - `_AGSubgraphIsValid` (`0x1b1a668a0`), `_AGSubgraphIsAncestor` (`0x1b1a66b1c`), `_AGSubgraphIntersects` (`0x1b1a66b3c`), `_AGSubgraphIsDirty` (`0x1b1a66b64`), `_AGSubgraphGetGraph` (`0x1b1a668c0`).
  - `_AGSubgraphApply` (`0x1b1a66b9c`) → `AG::Subgraph::apply` (`0x1b1a5d36c`, no cruza contexto; entrega pendientes si coincide el resumen).
  - `_AGSubgraphUpdate` (`0x1b1a66b8c`) → `AG::Subgraph::update` (`0x1b1a5cc84`, sí cruza contexto; llama a `call_update`, `invalidate_subgraphs` `0x1b1a5ac84`, `update_attribute` `0x1b1a4edf0`).
  - `_AGSubgraphGetCurrent` (`0x1b1a667c4`), `_AGSubgraphSetCurrent` (`0x1b1a667ec`, si `param_1` ya invalidado lee `*(param_1+0x10)==0` y limpia TLS sin abortar).
- **Motor:**
  - [Subgraph.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph.swift), [Subgraph+AppleCreate.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph+AppleCreate.swift), [Subgraph+AppleNames.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph+AppleNames.swift), [Subgraph+Current.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph+Current.swift), [SubgraphTable.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/SubgraphTable.swift), [Graph+AppleChildren.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Graph+AppleChildren.swift).

### 2.7 Contextos compartidos, contadores y observadores
- **Nativo (Ghidra XREFs):**
  - `_AGGraphCreate` (`0x1b1a6c42c`) → `_AGGraphCreateShared` (`0x1b1a6c33c`, comprueba `[shared+0x58]==1` → trampa `_AGGraphCreateShared.cold.1` `0x1b1a7e70c`) → `AG::Graph::Context::Context` (`0x1b1a52f64`).
  - `_AGGraphSetUpdateCallback` (`0x1b1a6c654`), `_AGGraphSetInvalidationCallback` (`0x1b1a6c6a8`), `_AGGraphSetNeedsUpdate` (`0x1b1a6c6fc`), `_AGGraphGetCounter` (`0x1b1a6c4dc`), `_AGGraphGetContext` (`0x1b1a6c4b8`), `_AGGraphSetContext` (`0x1b1a6c494`): **todos** comprueban `[ctx+0x58]==1` y abortan sobre grafo invalidado.
  - `_AGGraphWithMainThreadHandler` (`0x1b1a6cb18`, llamado desde `AGGraphRef.withMainThreadHandler` `0x1b1a76e68`, también comprueba grafo invalidado).
  - `_AGSubgraphAddObserver` (`0x1b1a66910`) → `AG::Subgraph::add_observer` (`0x1b1a5bbec`); `_AGSubgraphRemoveObserver` (`0x1b1a66938`) → `remove_observer` (`0x1b1a5bcec`, swap-remove); `notify_observers` (`0x1b1a5bb1c`).
- **Motor:**
  - [Graph+Shared.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+Shared.swift), [GraphStorage.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphStorage.swift), [GraphContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphContext.swift), [Graph+Counters.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+Counters.swift), [Graph+CallbackNames.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+CallbackNames.swift), [Graph+MainThreadHandler.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+MainThreadHandler.swift), [Graph+Observation.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+Observation.swift).

### 2.8 Invalidación diferida de subgrafos
- **Nativo (Ghidra XREFs):**
  - `_AGGraphBeginDeferringSubgraphInvalidation` (`0x1b1a6c72c`), `_AGGraphEndDeferringSubgraphInvalidation` (`0x1b1a6c75c`, llamado por `AGGraphRef.withoutSubgraphInvalidation` `0x1b1a76d60`) → `AG::Graph::invalidate_subgraphs` (`0x1b1a5ac84`).
  - `_AGSubgraphInvalidate` (`0x1b1a6688c`) → `AG::Subgraph::invalidate_and_delete_` (`0x1b1a5bda0`) → encola si hay actualización/diferimiento/handler, o ejecuta `AG::Subgraph::invalidate_now` (`0x1b1a5add0`) + drena pendientes LIFO.
- **Motor:**
  - [Graph+Invalidation.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Graph+Invalidation.swift): `beginDeferringSubgraphInvalidation`, `endDeferringSubgraphInvalidation`, `withoutSubgraphInvalidation`, `invalidate(_:allowingSyntheticRoot:)`, `flushDeferredInvalidations`.

### 2.9 Comparación, layout y reflexión
- **Nativo (Ghidra XREFs):**
  - `_AGCompareValues` (`0x1b1a51d24`, llamado desde adaptador Swift `0x1b1a7920c`, que hace OR con `0x100` COW) → `AG::LayoutDescriptor::fetch` (`0x1b1a62c20`, asíncrono salvo bit `0x200`) → `AG::LayoutDescriptor::compare` (`0x1b1a60dfc`, cae a `compare_bytes_top_level` `0x1b1a60f28` si `desc==0`).
  - `_AGTypeApplyFields` (`0x1b1a51da8`), `_AGTypeApplyFields2` (`0x1b1a51df0`), `_AGTypeGetKind` (`0x1b1a51c7c`), `_AGTypeGetEnumTag` (`0x1b1a51eb4`), `_AGTypeProjectEnumData` (`0x1b1a51f24`), `_AGTypeInjectEnumTag` (`0x1b1a51f94`), `_AGTypeApplyEnumData` (`0x1b1a52004`), `_AGTypeApplyMutableEnumData` (`0x1b1a521d8`), `_AGTuple*` (`0x1b1a4cd4c..0x1b1a4d1dc`).
- **Motor:**
  - [CompareValues.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/CompareValues.swift), [ComparisonLayoutCache.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ComparisonLayoutCache.swift), [ComparisonPlan.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ComparisonPlan.swift), [ValueComparator.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ValueComparator.swift), [Metadata.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/Metadata.swift), [TupleType.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/TupleType.swift).

### 2.10 Indirectos y offsets
- **Nativo (Ghidra XREFs):**
  - `_AGGraphGetIndirectAttribute` (`0x1b1a6d1c8`).
  - `_AGGraphSetIndirectAttribute` (`0x1b1a6d1ec`, llamado por `IndirectAttribute.set_source` `0x1b1a79288`) → si `source == .nil` (`2`), `AG::Graph::indirect_attribute_reset` (`0x1b1a55cc0`); si no, `AG::Graph::indirect_attribute_set` (`0x1b1a55ad8`).
  - `_AGGraphResetIndirectAttribute` (`0x1b1a6d270`) → `AG::Graph::indirect_attribute_reset` (`0x1b1a55cc0`, revierte al `source` inicial si su página/seed sigue viva, o a `.nil`).
  - `_AGGraphGetIndirectDependency` (`0x1b1a6d2d0`), `_AGGraphSetIndirectDependency` (`0x1b1a6d32c`) → `AG::Graph::indirect_attribute_set_dependency`.
  - `_AGGraphVerifyType` (`0x1b1a6d558`, retorna si `(id & 3) != 0`).
- **Motor:**
  - [IndirectAttribute.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/IndirectAttribute.swift), [Graph+IndirectResolution.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+IndirectResolution.swift), [Attribute+IndirectDependency.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+IndirectDependency.swift), [Graph+OffsetAttribute.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Graph+OffsetAttribute.swift), [Graph+EdgePartialCompare.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+EdgePartialCompare.swift), [AnyAttribute+Introspection.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Identity/AnyAttribute+Introspection.swift).

### 2.11 Caché de atributos por subgrafo
- **Nativo (Ghidra XREFs):**
  - `_AGGraphReadCachedAttribute` (`0x1b1a6cd0c`) y `_AGGraphReadCachedAttributeIfExists` (`0x1b1a6d028`) → `read_cached_attribute` (`0x1b1a6cd58`):
    - Resuelve subgrafo dueño (`owner` si `>= 4`, si no el de la regla en ejecución, si no `Subgraph.current`).
    - Llama a `AG::Subgraph::cache_fetch` (`0x1b1a5d7b0`, envejecimiento y reciclaje a edad `>= 2`, expulsión a `0xff`).
    - **Condición observada en desensamblado:** cuando hay actualización activa (`uVar11 != 0`), calcula `uVar2 = (param_5 ^ 0xffffffff) & 1` y pasa `uVar2` como opciones de entrada a `index_of_input_slow`/`input_value_ref_slow`. Fuera de actualización llama `value_ref` + `AG::Subgraph::cache_insert` (`0x1b1a5daa4`).
- **Motor:**
  - [Rule+CachedValue.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/Rule+CachedValue.swift), [Graph+NodeCache.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Graph+NodeCache.swift), [SubgraphNodeCache.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/SubgraphNodeCache.swift). Ignora completamente `AGCachedValueOptions`.

### 2.12 Cancelación y plazos (`deadline`)
- **Nativo (Ghidra XREFs):**
  - `_AGGraphCancelUpdate` (`0x1b1a6e668`) → exige `UpdateStack` en TLS → `UpdateStack::cancel` (`0x1b1a4ed88`).
  - `_AGGraphCancelUpdateIfNeeded` (`0x1b1a6e6a4`) → exige `UpdateStack` en TLS → devuelve `Bool`: `1` si ya cancelado o si `passed_deadline_slow` (`0x1b1a54224`) devuelve `1` (y llama `cancel`); `0` en otro caso.
  - `_AGGraphUpdateWasCancelled` (`0x1b1a6e71c`) → `UpdateStack::cancelled` (`0x1b1a4f624`).
  - `_AGGraphGetDeadline` (`0x1b1a6cb7c`), `_AGGraphSetDeadline` (`0x1b1a6cba0`), `_AGGraphHasDeadlinePassed` (`0x1b1a6cbd0`, devuelve `0` si no hay actualización activa en TLS).
- **Motor:**
  - [Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift#L22-L40) y [Graph+Deadline.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Deadline.swift): `cancelUpdateIfNeeded()` es de instancia y retorna `Void` (no `Bool`); `hasDeadlinePassed` es de instancia y evalúa `ContinuousClock.now > deadline` incluso sin actualización activa.

### 2.13 Destrucción, introspección y búsqueda BFS
- **Nativo (Ghidra XREFs):**
  - `_AGGraphInvalidate` (`0x1b1a6c458`) → `AG::Graph::Context::~Context` (`0x1b1a52ff0`) → invalida subgrafos del contexto, decrementa refcount, llama a `AG::Graph::~Graph` (`0x1b1a53da4`) si llega a 0, libera callbacks al final.
  - `AG::Subgraph::graph_destroyed` (`0x1b1a5b9e8`), `AG::Subgraph::~Subgraph` (`0x1b1a5e118`), `AG::Node::destroy` (`0x1b1a656b4`) → `AG::Node::destroy_self` (`0x1b1a658bc`).
  - `_AGGraphSearch` (`0x1b1a6e820`, llamado por `AGAttribute.breadthFirstSearch` `0x1b1a75370` y `Attribute.breadthFirstSearch` `0x1b1a762d8`) → `AG::Graph::breadth_first_search` (`0x1b1a64780`).
  - `_AGGraphGetAttributeInfo` (`0x1b1a6d424`), `_AGGraphGetAttributeGraph` (`0x1b1a6c7a0`), `_AGGraphGetAttributeSubgraph` (`0x1b1a6c830`) / `2` (`0x1b1a6c850`).
- **Motor:**
  - `Graph.deinit` / `Graph.invalidate()` ([Graph.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift)), `GraphContext.invalidate()` ([GraphContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphContext.swift)), `ObservedAttribute.destroy()` ([ObservedAttribute.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/ObservedAttribute.swift)), `Graph.breadthFirstSearch` ([Graph+Introspection.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Debug/Graph+Introspection.swift)).

---

## 3. Clasificación de APIs y rutas por nivel de evidencia

| Subsistema / API o ruta | Clasificación | Tipo de evidencia | Referencias / notas |
|---|---|---|---|
| `Attribute(value:)`, `Attribute(_:)`, `StatefulRule`, diamantes, lazy eval | **Paridad diferencial demostrada** | Observación ejecutada (`NativeProbe`, `GraphFuzzer` DEFAULT/INDIRECT/CANCEL/RESUMABLE 0 diffs) | [COVERAGE.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/COVERAGE.md), [REGRESION-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/REGRESION-GRAFO.md) |
| `Graph(shared:)`: creación, `s1.apply { Subgraph(graph: g2) }`, `parentCount`, contadores `.subgraphs`/`.createdSubgraphs`, `s1.addChild(s2)`, `forEach` vs `update(flags:)`, ARC + `ObservedAttribute.destroy()` | **Paridad diferencial demostrada** | Observación ejecutada (sondas A–D, 1a/1b, ciclo de vida 5/5) + desensamblado + pruebas unitarias | Commit `b72edf9`, [SharedHandleSubgraphTests.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Tests/SwiftAttributeGraphTests/Unit/SharedHandleSubgraphTests.swift), [GraphOfHandleTests.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Tests/SwiftAttributeGraphTests/Unit/GraphOfHandleTests.swift) |
| `Graph(shared: g1)` tras `g1.invalidate()` | **Paridad diferencial demostrada** | Observación ejecutada hoy (`2_shared_after_invalidate`: nativo `rc=134`, motor `rc=133`) + desensamblado `_AGGraphCreateShared` (`0x1b1a6c33c`) | Solo difiere la señal (`SIGABRT` vs `SIGTRAP`) |
| `valueState` (reglas 25/8/89, `mutateBody` vs `invalidateValue`) | **Paridad diferencial demostrada** | Observación ejecutada (Bloque 4: 150/150 oráculo + `ver33`) + desensamblado | [CONTINUACION-GPT-BLOQUE4.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/CONTINUACION-GPT-BLOQUE4.md) |
| `Subgraph`: `intersects`, `forEach`, `update(flags:)`, `addChild` sobre hijo inválido, `parentCount` en inválido, diferimiento (`withoutSubgraphInvalidation`, `withMainThreadHandler`) | **Paridad diferencial demostrada** | Observación ejecutada (`ver6`–`ver17`, fuzzer, Bloque 2, `1a`/`2`) + desensamblado | [CATALOGO-REGLAS-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/CATALOGO-REGLAS-GRAFO.md) |
| `Graph` callbacks en contextos compartidos (`onUpdate`, `onInvalidation` con handles vivos) | **Paridad diferencial demostrada** | Observación ejecutada (Bloque 5: 23/23 líneas idénticas) | [CONTINUACION-GPT-BLOQUE5-CONTEXTOS-OBSERVADORES.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/CONTINUACION-GPT-BLOQUE5-CONTEXTOS-OBSERVADORES.md) |
| `Attribute(value:)` con `AG_ASYNC_LAYOUTS=0` (comparación `equatableAlways`) | **Paridad diferencial demostrada** | Observación ejecutada (`CurrentMaster-2026-12-01`: 0/10 000 diffs en Debug y Release) | [classification-summary.json](file:///Users/erhusoft/Frameworks%20Swift/tools/GraphContinuationProbe/Results/CurrentMaster-2026-12-01/classification-summary.json), [HALLAZGOS-VALUES.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/HALLAZGOS-VALUES.md#L880-L890) |
| `Metadata.forEachField` (`struct`/`enum`/`tuple`), `_AGTypeApplyFields2` | **Paridad diferencial demostrada** | Observación ejecutada (`ver11d`, `ver12d`, `ver13b6–7`) + desensamblado (`0x1b1a51df0`) | [CATALOGO-REGLAS-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/CATALOGO-REGLAS-GRAFO.md#L47) |
| `Graph.outputValue` / `setOutputValue`, `AnyAttribute` introspección (`valueType`, `_bodyType`, `_bodyPointer`, `indirectDependency`), `Rule.cachedValue` (sin `options`), `compareValues` `0x103`/`0x303` | **Comportamiento respaldado parcialmente** | Medidos en nativo en escenarios dedicados (`o1`–`o11`, `c0`–`c13`, `v1`–`v5`) + pruebas unitarias locales, pero no cubiertos en adaptador diferencial continuo ni todas las aristas/edge cases | [COVERAGE.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/COVERAGE.md) (niveles `M`) |
| Cascadas de observadores con hijos compartidos y drop de handles (`ver15c2–5`, `ver16c1–4`, `ver17b1–4`) | **Comportamiento respaldado parcialmente** | `ver16c2` corregido y medido; los otros 3 casos (`ver16c1`/`c3`/`c4`) sin re-ejecución diferencial | [ESTADO-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/ESTADO-GRAFO.md) (#10) |
| Políticas SwiftUI `viewValue`, `stateWrite`, `environment` sobre compuestos/tuplas/modificadores en 15.8.3 | **Comportamiento respaldado parcialmente** | Medición nativa parcial (9 iniciales + 17 R5 + §37–§41 en `HALLAZGOS-VALUES.md`); `environment → @State` precalentamiento difiere en modelo actual (§40) | [HALLAZGOS-VALUES.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/HALLAZGOS-VALUES.md#L820-L868) |
| `Graph.addInput` entre contextos compartidos (`g1` ↔ `g2 = Graph(shared: g1)`) | **Corregida; paridad verificada** | Hallazgo original: nativo aceptaba y motor abortaba. Corregido en `e3b0a63`; pruebas focalizadas y suites completas Debug/Release pasaron. | `Graph+AddInput.swift`; [AddInputTests.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Tests/SwiftAttributeGraphTests/Unit/AddInputTests.swift) |
| `g.setNeedsUpdate()`, `setUpdateCallback(_:)`/`onUpdate(_:)` y `setInvalidationCallback(_:)`/`onInvalidation(_:)` sobre `Graph` invalidado | **Corregida en `e41b2e2`; paridad verificada** | Desensamblado + XREFs (`0x1b1a6c6fc`, `0x1b1a6c654`, `0x1b1a6c6a8` → `_AGGraphCreateShared.cold.1` `0x1b1a7e70c`) y sondas diferenciales directas en Debug y Release (4/4: controles vivos `rc=0`, las 3 APIs tras `invalidate()` abortan: nativo `rc=134`, motor `rc=133`); suites completas secuenciales 946/946 Debug y 945/945 Release | [GraphContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphContext.swift#L54-L83), [GraphOnUpdateTests.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Tests/SwiftAttributeGraphTests/Unit/GraphOnUpdateTests.swift), [GraphOnInvalidationTests.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Tests/SwiftAttributeGraphTests/Unit/GraphOnInvalidationTests.swift) |
| `Subgraph.current = deadSubgraph` | **Corregida en `384f8c0`; paridad verificada** | Desensamblado + XREFs (`_AGSubgraphSetCurrent` `0x1b1a667ec`, `_AGSubgraphGetCurrent` `0x1b1a667c4`, `AG::Subgraph::clear_object` `0x1b1a66650`, `AGSubgraphRef.apply` `0x1b1a7a178`) y sondas diferenciales directas en Debug y Release (5/5 `rc=0` idénticos); suites completas secuenciales 950/950 Debug y 949/949 Release | [Subgraph+Current.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph+Current.swift#L27-L37), [SubgraphCurrentTests.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Tests/SwiftAttributeGraphTests/Unit/SubgraphCurrentTests.swift) |
| `Attribute.validate()` / `verify(type:)` sobre `IndirectAttribute` | **Diferencia confirmada** | Observación ejecutada hoy (`5_verify_indirect`: nativo `rc=0`, motor `rc=133`) + desensamblado (`0x1b1a6d558`) | [Attribute+Verify.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+Verify.swift#L7) |
| `Attribute.prefetchValue()` con deadline vencido | **Corregida en `0d5f53c`** | Hallazgo original confirmado por sonda y desensamblado (`0x1b1a6e090`). Cuatro casos coinciden en Debug/Release; suites completas 938/938 y 937/937. | `Attribute+PrefetchValue.swift`; `PrefetchValueTests.swift` |
| `changedValue(options: rawValue: 4)` y reglas sucias consultadas fuera de regla | **Corregida; paridad verificada** | Hallazgo original confirmado por sonda. Corregido en `390f5b9`; sondas Debug/Release y suites completas pasaron. | `Attribute+ChangedValue.swift`, `RuleContext.swift`, `AnyRuleContext.swift`, `Graph+Update.swift`; pruebas `AttributeChangedValueTests` y `RuleContextValueAndFlagsTests` |
| `RuleContext(attribute:).update(body:)` fuera de actualización | **Corregida en `146b4d0`** | Hallazgo original confirmado por sonda. Cambio instala frame/TLS y coincide con nativo en Debug/Release; suite completa conjunta 938/938 y 937/937. | `Graph+Update.swift`, `RuleContext.swift`, `AnyRuleContext.swift`, `Graph+OutputValue.swift`; `RuleContextUpdateBodyTests.swift` |
| `Attribute.updateValue()` sobre `IndirectAttribute` | **Diferencia confirmada** | Observación ejecutada hoy (`9_updateValue_on_indirect`: nativo `rc=134`, motor `rc=0`) + desensamblado (`0x1b1a6dff8`) | [Graph+Update.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Update.swift#L364-L372) |
| `IndirectAttribute`: `source`/`dependency`/`value`/`wrappedValue` `mutating` vs `nonmutating` | **Diferencia confirmada** | Verificación de firma Swift + fallo de compilación sobre `let` en código y interfaz nativa | [IndirectAttribute.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/IndirectAttribute.swift#L34-L89), [COVERAGE.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/COVERAGE.md) (#17) |
| `Graph.cancelUpdateIfNeeded` (instancia `Void` vs estático `Bool`) y `hasDeadlinePassed` (instancia vs estático ligado a TLS) | **Diferencia confirmada** | Desensamblado (`0x1b1a6e6a4`, `0x1b1a6cbd0`) + lectura directa de firmas | [Graph+Deadline.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Update/Graph+Deadline.swift#L14-L26) |
| `RuleContext.attribute.set` (no-op en motor) | **Sin verificar contra nativo** | Inspección local únicamente; falta determinar el contrato nativo con una sonda. | [RuleContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/RuleContext.swift#L54-L57) |
| Ventana fría asíncrona de `LayoutDescriptor::fetch` (`VALUES` y `ALL` `ec-only`) | **Diferencia aceptada** | Observación ejecutada (`AG_ASYNC_LAYOUTS=0` → 0 diffs) + desensamblado (`0x1b1a62c20`) | [HALLAZGOS-VALUES.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/HALLAZGOS-VALUES.md#L880-L890) (#14) |
| Reciclaje de páginas/offsets (`PageTable`, `NodeTable`) y frontera de aristas en `forEach`/`cachedValue` | **Diferencia aceptada** | Observación ejecutada (`CACHED`: `1164`, `203605`, `203892`; 80-op: `4863`, `6786`; `ver26` 33/49) | [COVERAGE.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/COVERAGE.md) (#6, #12), [AJUSTE-ESPACIO-ARISTAS.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/AJUSTE-ESPACIO-ARISTAS.md) |
| Comportamientos indefinidos o fallos sin guardia en nativo: leer atributo muerto (E9), `Rule.attribute`/`context` fuera de regla (E10), `outputValue` fuera de update (E11), `cachedValueIfExists` sin caché previa (E12), señales `-6` vs `-5` | **Diferencia aceptada** | Observación ejecutada (`ver17a0–9`, `c10`, etc.) | [CATALOGO-REGLAS-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/CATALOGO-REGLAS-GRAFO.md#L76-L80) |
| `Graph.makeInput`/`makeRule` sin `Subgraph.current` (no abortan; sí abortan los constructores Apple `Attribute(...)`) | **Diferencia aceptada** | Pruebas unitarias + especificación explícita | [COVERAGE.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/COVERAGE.md) (#1) |
| `ver19a8` (`addInput` + `mutateBody` + write en regla no ejecutada) | **Diferencia aceptada** | Observación ejecutada | [ESTADO-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/ESTADO-GRAFO.md) (#11) |
| `RuleContext.hasChanged(_:)` | **Sin verificar** | Solo pruebas unitarias locales (nivel `S`) | [RuleContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/RuleContext.swift#L84-L87) |
| `AGCachedValueOptions.option1` dentro de regla + `owner != nil` en `cachedValue`/`cachedValueIfExists` | **Sin verificar** | Desensamblado muestra `uVar2 = (param_5 ^ ~0) & 1` en `read_cached_attribute` (`0x1b1a6cd58`); sin medición diferencial en regla activa | [Rule+CachedValue.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/Rule+CachedValue.swift) |
| `AGChangedValueFlags.requiresMainThread` (`0x2`) en `valueAndFlags` con `AGValueOptions` bit 1 (`syncMainRef`) | **Sin verificar** | Desensamblado en `input_value_ref_slow` (`0x1b1a56e54`: `*param_7 |= 2`); motor nunca emite `.requiresMainThread` | [Attribute+ValueAndFlags.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+ValueAndFlags.swift) |
| `withMainThreadHandler` despachando en otro hilo (background → main) | **Sin verificar** | No ejecutado diferencialmente; solo mismo hilo en fuzzer/oráculo | [CATALOGO-REGLAS-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/CATALOGO-REGLAS-GRAFO.md#L86) |
| Doble evaluación de una regla cancelada leída a través de un `IndirectAttribute` | **Sin verificar** | Pendiente registrado en [REGRESION-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/REGRESION-GRAFO.md#L111) | Sin sonda diferencial todavía |
| `Graph.breadthFirstSearch` con combinaciones de `SearchOptions` (`inputs`, `outputs`, `traverseInputs`, `traverseOutputs`, indirectos) | **Sin verificar** | Solo pruebas unitarias locales; no comparada contra `_AGGraphSearch` (`0x1b1a6e820`) | [Graph+Introspection.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Debug/Graph+Introspection.swift) |
| `IndirectAttribute.resetSource()` tras morir la fuente inicial + `addInput` con destino indirecto | **Sin verificar** | Desensamblado en `indirect_attribute_reset` (`0x1b1a55cc0`) y `_AGGraphAddInput` (`0x1b1a6d5fc`); sin sonda diferencial | [Graph+IndirectResolution.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph+IndirectResolution.swift) |
| `RuleContext.value.set` sobre `RuleContext(attribute:)` para nodo no-`RawCachedRuleNode` dentro de `update(body:)` | **Sin verificar** | Lectura de código ([RuleContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Rule/RuleContext.swift#L67-L72)); no medido contra nativo | Posible hueco si un caller usa `RuleContext(attribute: a).value = x` |
| `TupleType` mutación/destrucción de elementos (`_AGTupleSetElement`, `_AGTupleDestroyElement`) | **Sin verificar** | Pruebas unitarias locales; sin sonda diferencial completa en 15.8.3 | [TupleType.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Comparison/TupleType.swift) |
| `contextThreadUpdating` en lecturas anidadas cruzando dos contextos | **Sin verificar** | Comentado como `[?]` en [GraphContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphContext.swift#L97-L98) | El motor recorre `frames.reversed()` |

---

## 4. Diferencias confirmadas y aceptadas con su alcance práctico

### Diferencias confirmadas corregidas
1. **`addInput` entre contextos compartidos:** corregido en `e3b0a63`; ver tabla de seguimiento.
2. **`changedValue(options: rawValue: 4)` y lecturas externas de reglas sucias:** corregido en `390f5b9`; ver tabla de seguimiento.
3. **`RuleContext.update(body:)` fuera de actualización activa:** corregido en `146b4d0` y verificado contra el nativo en Debug/Release.
4. **`Attribute.prefetchValue()` con deadline vencido:** corregido en `0d5f53c` y verificado con cuatro escenarios nativos en Debug/Release.
5. **`setNeedsUpdate()` / `setUpdateCallback(_:)` / `setInvalidationCallback(_:)` en `Graph` invalidado:** corregido en `e41b2e2` ([GraphContext.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Graph/GraphContext.swift#L54-L83)) y verificado por sondas diferenciales directas para las 3 APIs en Debug y Release.
6. **`Subgraph.current = deadSubgraph`:** corregido en `384f8c0` en [Subgraph+Current.swift](file:///Users/erhusoft/Frameworks%20Swift/AttributeGraph/Sources/SwiftAttributeGraph/Subgraph/Subgraph+Current.swift#L27-L37) y verificado en 5 escenarios diferenciales (incluyendo `nil` previo, subgrafo vivo previo y restauración de `apply`) en Debug y Release.

### Diferencias confirmadas pendientes de corrección
1. **`Attribute.validate()` / `verify(type:)` sobre indirectos (`Attribute+Verify.swift:7`) y `updateValue()` sobre indirectos (`Graph+Update.swift:364`):** Contratos de precondición invertidos respecto al nativo (`_AGGraphVerifyType` acepta no-directos; `_AGGraphUpdateValue` los rechaza).
2. **Firmas Swift de `IndirectAttribute` (`IndirectAttribute.swift:34-89`) y `Graph+Deadline.swift:14-26`:** Impiden compilar código idiomático de Apple (`let ind = IndirectAttribute(...); ind.source = ...`, `if Graph.cancelUpdateIfNeeded() { ... }`, `Graph.hasDeadlinePassed` estático).

### Diferencias aceptadas (diseño documentado)
- **Ventana fría asíncrona de `LayoutDescriptor::fetch` (`#14`):** El motor compara deterministamente sin hilo de fondo en `Attribute(value:)`. Solo afecta contadores `ec` transitorios en el primer arranque; 0 diferencias de valor y 0 diferencias con `AG_ASYNC_LAYOUTS=0`.
- **Layout de páginas y reciclaje de slots (`#6`, `#12`):** El motor no replica el empaquetado de bytes interno de páginas de 512 B ni el reutilizado exacto de offsets crudos de `AG::data::table`. Solo observable en el orden entre páginas de `forEach` y en colisiones de IDs reciclados de atributos ya destruidos en caché.
- **Guardas de seguridad ante UB nativo (`E9`–`E13`):** El motor falla limpiamente con `preconditionFailure` (o retorna `nil` en `cachedValueIfExists` sin tabla previa) donde nativo desreferencia memoria liberada o una clausura nula.
- **Diferencia de señal en abortos (`SIGABRT`/134 vs `SIGTRAP`/133):** Propia de usar `precondition` de Swift frente a `abort()` de C++.
- **Fuera de alcance deliberado:** Profiling/tracing (`_AGGraphStartTracing*`, `_AGGraphStartProfiling*`), grabación de árbol (`_AGSubgraphBeginTreeElement*`), `ArchiveJSON`, zonas malloc (`_AGGraph*MallocZone`) y `Graph.typeIndex`.

---

## 5. Semillas residuales del fuzzer y su relación con rutas incompletas

Inspeccionando el generador real ([GraphFuzzer.swift](file:///Users/erhusoft/Frameworks%20Swift/tools/GraphContinuationProbe/Sources/Probe/GraphFuzzer.swift) y [GraphFuzzerExt.swift](file:///Users/erhusoft/Frameworks%20Swift/tools/GraphContinuationProbe/Sources/Probe/GraphFuzzerExt.swift)) y los diffs conservados en [CurrentMaster-2026-12-01/fuzz-debug](file:///Users/erhusoft/Frameworks%20Swift/tools/GraphContinuationProbe/Results/CurrentMaster-2026-12-01/fuzz-debug) y [Block4-2026-11-29/final80-debug](file:///Users/erhusoft/Frameworks%20Swift/tools/GraphContinuationProbe/Results/Block4-2026-11-29/final80-debug):

| Semilla(s) | Fase | Trazado exacto `operación → API → función interna` | Causa confirmada | ¿Relación con huecos nuevos/rutas sin verificar? |
|---|---|---|---|---|
| `1164`, `203892` | `CACHED` (40 ops) | Paso 14/15 `cac_get` → paso 17/18 `iv` destruye el subgrafo del input `a1` → paso 37/21 `cac_if` (`Rule.cachedValueIfExists`) → `Graph.existingCachedAttribute` → `SubgraphNodeCache.lookup` (`GFCachedTestRule.==` compara `AttributeID`) | **Diferencia aceptada #6:** al reciclar slots/offsets tras destruir `s1`/`s0`, el nuevo input vivo coincide o no con el ID crudo almacenado en la clave cacheada de un subgrafo distinto (`v=nil` nativo vs `v=4`/`12` motor). | **NO** tiene relación con `AGCachedValueOptions.option1` (en ambos `cac_if` se ejecuta fuera de regla y con `options: []`). |
| `203605` | `CACHED` (40 ops) | Paso 36 `sf:a2:8` → paso 37 `fe:s0:9:1` (`Subgraph.forEach`) → `SubgraphTable` / `PageTable` (`a2,a5,a3,a0` nativo vs `a5,a3,a2,a0` motor) | **Diferencia aceptada #12:** frontera de páginas de 512 B (`PageTable` + reserva de 320 B de caché): los nodos caen en páginas distintas respecto a nativo, alterando el orden de iteración entre páginas. | **NO** es un fallo de la regla de orden LIFO intra-página ni de `Graph(shared:)`. |
| `4863`, `6786` | `DEFAULT` (80 ops) | `4863` paso 58.h0 y 61.w1 (`fe:s3:10` / `fe:s0:2`: `a10,a6,a1...` vs `a6,a1,a10...`); `6786` paso 74 (`fe:s2:10`: `a11,a6` vs `a6,a11`) → `Subgraph.forEach` → recorrido por páginas | **Diferencia aceptada #12:** el fuzzer acumula muchas aristas/nodos en 80 ops y cruza frontera de página en distinta posición que nativo ([AJUSTE-ESPACIO-ARISTAS.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/AJUSTE-ESPACIO-ARISTAS.md)). | **NO** tiene relación con ninguno de los 8 huecos confirmados en §3. |
| `1447`, `3904`, `202162` y las ~172–179 de `VALUES` | `ALL` y `VALUES` (40 ops) | `val_wr` (`Double` `0.0/-0.0` o `Array` reconstruido) → `val_rd` (`Attribute.value`) → `Graph.setValue` / `AG::Graph::value_set_internal` → `LayoutDescriptor::fetch` (`0x1b1a62c20`) | **Diferencia aceptada #14:** ventana fría asíncrona de `LayoutDescriptor::fetch` (solo `ec=2` vs `ec=1`, valores idénticos; con `AG_ASYNC_LAYOUTS=0` baja a **0/10 000** en Debug y Release). | **NO** tiene relación con huecos algorítmicos del motor. |

**Cobertura explícitamente ausente en el fuzzer (sin relación con semillas residuales):**
- `GraphFuzzer.swift:576` filtra `attrs[src].isCtxB == attrs[dst].isCtxB` → **nunca** ejecuta `addInput` cruzando contextos.
- Nunca invalida `Graph` antes de llamar a `setNeedsUpdate`/callbacks ni crea `Graph(shared:)` de un grafo invalidado.
- Nunca asigna `Subgraph.current` directamente, ni llama `verify(type:)`/`validate()`, ni `prefetchValue()` con deadline, ni `changedValue(options: raw=4)`, ni `RuleContext.update`, ni `resetSource()`, ni `indirectDependency`, ni `cachedValue(owner: != nil)`, ni `breadthFirstSearch`.

---

## 6. Lista priorizada de rutas sin verificar y sondas diferenciales mínimas

Ordenadas por impacto práctico en `SwiftUICore` y cercanía a diferencias ya descubiertas:

1. **Prioridad 1 — `Rule.cachedValue(options: .option1, owner: ...)` dentro de una regla activa + `owner != nil`:**
   - *Hipótesis (Ghidra `0x1b1a6cd58`):* `uVar2 = (param_5 ^ ~0) & 1` altera el bit `syncMainRef` de la arista registrada al leer una regla cacheada dentro de otra regla; y `owner != nil` con un atributo de otro subgrafo/contexto debe alojar la entrada en el subgrafo de `owner`.
   - *Sonda mínima:* regla `outer` en `s1` lee `cachedRule.cachedValue(options: [], owner: attrInS2)` y `cachedRule.cachedValue(options: .init(rawValue: 1), owner: attrInS2)`; mutar el input, verificar re-evaluación de `outer`, ubicación en `s2` (invalidando `s2`) y flags de entrada.
2. **Prioridad 2 — Regla cancelada leída a través de un `IndirectAttribute` (pendiente histórico de [REGRESION-GRAFO.md](file:///Users/erhusoft/Frameworks%20Swift/docs/AttributeGraph/REGRESION-GRAFO.md#L111)):**
   - *Hipótesis:* al cancelar la actualización de una regla `r` accedida vía `ind = IndirectAttribute(source: r)`, comprobar si el número de evaluaciones y el estado de `hasValue`/`valueState` coinciden al re-leer `ind.value`.
   - *Sonda mínima:* `r` cancela en la 1.ª evaluación; leer `ind.value` dos veces (cancelando en la 1.ª, completando en la 2.ª) y comparar `evals`, `v1`, `v2`, `hasValue` y `valueState`.
3. **Prioridad 3 — `RuleContext.value.set` en `RuleContext(attribute:)` dentro de `update(body:)` y `RuleContext.hasChanged(_:)`:**
   - *Hipótesis:* verificar en nativo si `RuleContext(attribute: r).update { ctx.value = 99 }` escribe efectivamente en el atributo `r` (vía `_AGGraphSetOutputValue`) y si `ctx.hasChanged(a)` coincide en 1.ª ejecución, tras cambio de `a`, tras cambio sin re-leer y para un atributo no leído nunca.
   - *Sonda mínima:* 4 casos en un proceso: `hasChanged` en 1.ª corrida, 2.ª sin cambio, 2.ª con cambio, atributo no dependiente + escritura vía `RuleContext(attribute:).value = ...`.
4. **Prioridad 4 — `IndirectAttribute.resetSource()` con fuente inicial viva vs. muerta + `addInput` con destino indirecto:**
   - *Hipótesis (Ghidra `0x1b1a55cc0` y `0x1b1a6d5fc`):* `resetSource()` debe restaurar a `.nil` (sin abortar en el reset) si la fuente inicial murió, y marcar sucio a los lectores; `ind.addInput(x)` debe abortar (`non-direct attribute id`) en nativo.
   - *Sonda mínima:* dos procesos separados (uno para `resetSource()` tras invalidar el subgrafo de la fuente inicial; otro para `ind.projectedValue.addInput(a)`).
5. **Prioridad 5 — `AGChangedValueFlags.requiresMainThread` (`valueAndFlags` con `options: .inputOptionsSyncMainRef`):**
   - *Hipótesis (Ghidra `0x1b1a56e54`):* cuando una regla lee un atributo con bit 1 de `options` (`0x2`) y el nodo tiene el flag correspondiente, nativo devuelve `.requiresMainThread` (`0x2`) en `valueAndFlags`.
   - *Sonda mínima:* regla leyendo atributo con `valueAndFlags(options: .init(rawValue: 2))` en tipos triviales y con referencias (no-POD).
6. **Prioridad 6 — `Graph.breadthFirstSearch` (`_AGGraphSearch` `0x1b1a6e820`) y cascadas `ver16c1`/`c3`/`c4`:**
   - *Sonda mínima:* grafo pequeño (input → regla → indirecto → regla) recorriendo con cada combinación de `SearchOptions` (orden de visita y retorno `Bool` de parada temprana), y re-ejecutar `ver16c1–4` en ambos binarios.
7. **Prioridad 7 — `contextThreadUpdating` en lecturas anidadas cruzando `g1` ↔ `g2 = Graph(shared: g1)` y `withMainThreadHandler` desde hilo secundario:**
   - *Sonda mínima:* regla en `g1` lee regla sucia en `g2`; dentro de la regla de `g2` consultar `g1.counter(for: .contextThreadUpdating)` y `g2.counter(for: .contextThreadUpdating)` (comprueba si nativo mira toda la pila de frames o solo el frame superior).

---

## 7. Estado de Git de la auditoría original y limitaciones del análisis

- **Estado del repositorio durante la auditoría original:** rama `master`, `HEAD b72edf9`, árbol limpio. Ese estado es una fotografía histórica; los arreglos posteriores están registrados en la tabla de seguimiento inicial.
- **Estado del motor al cerrar `390f5b9`:** rama `master`, `HEAD 390f5b9`, árbol limpio en ese momento. Se integraron los arreglos `e3b0a63` y `390f5b9`.
- **Estado del motor al cerrar esta corrección:** rama `master`, `HEAD 384f8c0`; las correcciones de `RuleContext.update` (`146b4d0`), `prefetchValue` (`0d5f53c`), APIs sobre `Graph` invalidado (`e41b2e2`) y `Subgraph.current` (`384f8c0`) están committeadas. Este informe se agregó en un commit documental posterior; al registrar el seguimiento, el árbol de código estaba limpio. No se reportan cambios en `SwiftUICore`.
  - Los binarios temporales de la sonda de verificación de 9 casos se crearon exclusivamente fuera del workspace, en `/private/tmp/ag-parity-audit-probe`.
- **Limitaciones explícitas del análisis:**
  1. Las 9 pruebas diferenciales ejecutadas hoy en `/private/tmp/ag-parity-audit-probe` se corrieron en configuración `debug` (1 corrida por proceso aislado, cada caso en proceso independiente); no se repitió la campaña completa de fuzzing ni las matrices históricas, reutilizando los artefactos ya registrados hasta `2026-12-01`.
  2. La verificación de `setNeedsUpdate()`, `setUpdateCallback(_:)` y `setInvalidationCallback(_:)` tras `g.invalidate()` quedó demostrada con sondas directas en procesos aislados (Debug y Release) además del desensamblado de `0x1b1a6c6fc`, `0x1b1a6c654` y `0x1b1a6c6a8`.
  3. Las rutas marcadas como **Sin verificar** en §3 y §6 (como `RuleContext.hasChanged`, `AGCachedValueOptions.option1` dentro de regla, `requiresMainThread`, `breadthFirstSearch`, `withMainThreadHandler` multihilo y `TupleType` mutación) no deben considerarse cerradas hasta ejecutar sus sondas diferenciales.