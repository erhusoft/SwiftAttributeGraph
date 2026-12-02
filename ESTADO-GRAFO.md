# Estado del motor de grafo (actualizado 2026-12-01)

Estado vigente del repositorio `AttributeGraph/`. Esta cabecera prevalece sobre las instantáneas históricas que siguen.

## Actualización GPT — política de `Attribute(value:)`, 2026-12-01

- **Rama integrada:** el trabajo de `gpt/continuacion` se adelantó por fast-forward a `master`. El commit más reciente es `8269a28` (`fix(compare): match native cold-to-warm value comparison`); `master` está 10 commits por delante de `origin/master`. No se hizo push.
- **Política actual:** `Attribute(value:)` usa `.equatableAlways`, que corresponde al modo nativo `0x103` de `External<T>`. El motor todavía no reproduce la transición asíncrona nativa entre comparación por bytes en frío y `Equatable.==` cuando el descriptor queda listo.
- **Prueba de regresión:** `AppleCreationAPITests.aValueAttributeUsesEquatableAlwaysForWrites` verifica que escribir `-0.0` sobre `0.0` no cambie la versión ni reemplace el valor. Falló antes del cambio y pasó después.
- **Pruebas del checkout actualizado:** las suites focalizadas `AppleCreationAPITests`, `EquatableAlwaysTests` y `CompareValuesTests` pasaron **26/26 en Debug y Release**. La suite completa pasó **900/900 en Debug**. En la suite Release completa fallaron dos umbrales de tiempo bajo carga; al repetir aisladas `IndirectRedirectPerformanceTests`, `MultiThreadContextPerformanceTests` y `HotReadPerformanceTests`, pasaron **4/4**.
- **Fuzzer `VALUES` (evidencia de copia temporal con el mismo cambio, no recompilada desde este checkout):** en 10.000 casos hubo **0 diferencias** contra nativo con `AG_ASYNC_LAYOUTS=0` en Debug y Release. Contra el nativo normal (`FUZZ_COUNT=1`) hubo **177 diferencias por configuración**, todas solo de contador (`ec-only`); no hubo diferencias de valor, estructura ni terminación. Los IDs de esas diferencias no quedaron registrados en el resumen, por lo que falta regenerar y guardar la tabla desde `master`.
- **Fases pendientes de repetir tras el cambio:** el último registro de `CACHED` fue de 3 diferencias (`1164`, `203605`, `203892`) y el de `ALL` fue de 3 diferencias (`1447`, `3904`, `202162`). Son cifras previas a `.equatableAlways`, no resultados actuales. Repetir `VALUES`, `CACHED` y `ALL` desde `master`, conservar las listas de semillas y distinguir las diferencias solo de contador.
- **Informe de valores:** la investigación detallada y el experimento temporal están en [HALLAZGOS-VALUES.md](HALLAZGOS-VALUES.md).

Las actualizaciones anteriores documentan estados ya superados y se conservan como historial.

## Actualización GPT — indirectos, reflexión y callbacks, 2026-11-29

- Cerrada la doble evaluación al leer por `IndirectAttribute` una regla cancelada: nativo y motor ejecutan la regla dos veces en total y dejan `valueState=89`. Implementación `07ec88e` y regresión unitaria `de1bb7b`. Suites completas posteriores: **894 debug / 893 release**, cero fallos (release sin paralelismo).
- Se compararon contra el binario nativo los escenarios `ver11d`, `ver12d`, `ver13b6/b7` y `cov79-e-metadata-for-each-field`: 14 trazas idénticas. La sonda de cobertura 79 ya invoca `Metadata.forEachField` también en el motor.
- Se comparó el conjunto de contextos compartidos y observadores: 23 líneas idénticas, incluidas escrituras de fuentes observadas y callbacks entre contextos. Detalle: [CONTINUACION-GPT-BLOQUE5-CONTEXTOS-OBSERVADORES.md](CONTINUACION-GPT-BLOQUE5-CONTEXTOS-OBSERVADORES.md).
- `ver26` (decisión de alcance cerrada): el asignador nativo de páginas y aristas (`alloc_bytes_recycle` con coincidencia exacta `size == block_size`, `realloc_bytes` *in-place*, `alloc_slow` y `vpos="post"`) queda verificado en `tools/NativeProbe/SimuladorAristas/sim.py` (`984/984` en matrices históricas, `5/5` en `IndependentEdgeMatrix`, `3/3` en `NovelEdgeMatrixV2`/`V3`). No se porta al motor: `SwiftAttributeGraph` conserva sus arrays separados de aristas y `AttributeID.rawValue` como `generation + slot`, aceptando la diferencia observable en el orden de `Graph.forEach` y la colisión funcional en `CACHED` (`1164` y `203892`, sin añadir `generation` a `SubgraphNodeCache.Key` porque el nativo sí acierta al reutilizar el mismo offset `536 → 536`). Detalle: [AJUSTE-ESPACIO-ARISTAS.md](AJUSTE-ESPACIO-ARISTAS.md).
- **Auditoría `CACHED` y `ALL` (40 ops, Debug y Release, `new_regressions: []` frente a `6633494`):**
  - `CACHED` (3): `1164` y `203892` (colisión de `slot` por offsets de `ver26`), `203605` (orden de `forEach` por página de `ver26`).
  - `ALL` (3): `1447` (`op 35`), `3904` (`op 31`) y `202162` (`op 32`) — todas corresponden a la diferencia conocida #14 de `VALUES` (ventana fría/caliente, solo contador `ec`: `2` nativo vs `1` motor, mismo `out=3`).
- **Experimento temporal de offsets:** `/private/tmp/ag-offset-prototype` modeló reservas virtuales de aristas sin cambiar los arrays reales. En ese prototipo, las trazas e IDs de `1164` y `203892` coinciden con nativo en Debug y Release; same-offset/different-offset controls también conservan los resultados nativos. La campaña CACHED no tuvo diferencias; ALL conserva las tres diferencias de contador descritas arriba. El prototipo no está integrado, no es cobertura del motor y no cambia los residuales enumerados aquí. Las matrices de offsets dieron 447/449 en Debug y Release (dos casos `ver33` siguen discrepando); el simulador nativo separado dio 984/984 en las matrices medidas, 5/5 en la matriz independiente y 3/3 en Novel V2/V3. Detalles del alcance del simulador: [AJUSTE-ESPACIO-ARISTAS.md](AJUSTE-ESPACIO-ARISTAS.md).

La reflexión se verificó únicamente en macOS arm64. **Windows queda diferido**: no hay build, runtime ni campaña de paridad disponible para continuar esa línea. No se selecciona aquí un siguiente cambio del motor; los residuales funcionales `1164` y `203892` dependen de la diferencia de offsets aceptada y solo se corrigieron en el experimento temporal.

## Actualización GPT — bloque 4, 2026-11-29

Cerrados los estados medidos **25/8/89**, incluida la diferencia entre mutación e invalidación explícita de reglas ya sucias. **893 debug / 892 release**, cero fallos; **150 observaciones nativas**; **160.000 pares**, cero regresiones nuevas frente a `1e85d63`. CACHED baja de **8 a 3** diferencias y ALL de **5 a 3**. Rendimiento dentro del límite de +10 %.

Siguiente: indirectos cancelados; aristas/diferencia 12; reflexión. Informe y límites: [CONTINUACION-GPT-BLOQUE4.md](CONTINUACION-GPT-BLOQUE4.md). Las actualizaciones anteriores se conservan como historia.

## Actualización GPT — bloque 3, 2026-11-29

Cerrado C1: pasada de caché tras `forEach` coincidente y limpieza de miembros al reciclar nodos. **888 debug / 887 release**, cero fallos; **126 observaciones nativas** y **160.000 pares diferenciales**, cero regresiones nuevas frente a `8755b54`. CACHED baja de **13 a 8** diferencias. Rendimiento dentro de +10 %.

Siguiente: valueState 25/8/89; indirectos cancelados; aristas/diferencia 12; reflexión. Informe y límites: [CONTINUACION-GPT-BLOQUE3.md](CONTINUACION-GPT-BLOQUE3.md). Las actualizaciones anteriores se conservan como historia.

## Actualización GPT — bloque 2, 2026-11-29

Cerrada la regla medida de `Subgraph.update`: selección por flags de cada subgrafo, limpieza antes de evaluar y propagación al enlazar hijos sucios. Suite **887 debug / 886 release**, cero fallos. Oráculo **96/96**; fuzzer **160.000 pares**, cero regresiones nuevas frente a `0c7b23d`. Rendimiento dentro del límite de +10 %.

Siguiente: barrido C1; valueState 25/8/89; indirectos cancelados; aristas/diferencia 12; reflexión. Detalle y límites: [CONTINUACION-GPT-BLOQUE2.md](CONTINUACION-GPT-BLOQUE2.md). Las secciones anteriores al bloque 2 se conservan como historia.

## Actualización GPT — 2026-11-28

Corregidos los contadores y solicitudes de contextos compartidos, el drenaje de `onUpdate` al entrar
en `Subgraph.update` y el conteo de offsets. Pruebas rojas antes de implementar; fuentes y pruebas
congeladas y comprobadas por hash durante la campaña.

- Debug **883** y release sin paralelismo **882**, 0 fallos; profundidad incluida.
- Oráculo dedicado **48/48 pares**; matrices A/B/C **192/192, 80/80, 135/135**; ver24 **25/25**,
  ver25 **129/129**, ver26 **33/49** (sin cerrar sus 16 diferencias), ver33 **40/40 líneas válidas**.
- Fuzzer: **140.000 pares de hasta 40 operaciones** y **20.000 de hasta 80**. Sin banderas,
  INDIRECT, RESUMABLE y CANCEL: 0 diferencias en ambos rangos y ambas configuraciones.
  CACHED conserva sus 13 semillas. VALUES y ALL muestran la ventana fría al usar un proceso por semilla;
  las **414 diferencias observadas** producen exactamente la misma traza con `0992676`: **0 regresiones nuevas**.
  A 80 operaciones, solo 4863 y 6786 en debug y release.
- Creación/liberación: **9,44 → 9,20 ms** y **18,39 → 18,08 ms**, medianas de tres frente a `0992676`;
  las dos pasan el límite de +10 %. Sin pasada de optimización.

La afirmación sobre `_dirty_flags` conservados al reciclar no se confirmó: las sondas nuevas crean
subgrafos limpios y el constructor nativo limpia el campo. No se cambia el motor sin ese escenario.
La regla por subgrafo sigue abierta: `ver42:G2` reproduce dos diferencias, `3a` y `3b`, de cancelación.

**Siguiente trabajo, en orden:** regla de `Subgraph.update` por subgrafo; barrido C1 de caché;
valueState 25/8/89; doble evaluación por indirecto; aristas/diferencia 12; reflexión.
También siguen pendientes la definición del supuesto pool y completar las fases compartidas/observadores.

Informe completo: [CONTINUACION-GPT-BLOQUE1.md](CONTINUACION-GPT-BLOQUE1.md).
Sondas y evidencia conservadas en `tools/GraphContinuationProbe/`.

## Historial anterior (conservar como referencia)

Lo que sigue registra los estados anteriores a `0992676`; sus listas de pendientes no sustituyen la cabecera.

## Cerrado y verificado por Gemini (commit `0e2d8ff`)
Fuzzer sin banderas 0 de 140.000 (40 operaciones); a 80 operaciones solo las semillas 4863 y 6786 (#12). Fases de extensión en 5.000 semillas: `INDIRECT` 0, `CANCEL` 0, `RESUMABLE` 0, `VALUES` 1 (frío contra caliente, aceptado), `CACHED` 6, `ALL` 4. Matrices A/B/C 192, 80, 135; `ver24` 25, `ver25` 129 de 129, `ver26` 33 de 49, `ver33` 40 de 40.

## Hecho pero sin verificar por Gemini (commit `d36b009`)
Cancelación como el nativo: una regla cancelada vuelve a correr solo si una entrada había cambiado al empezar; el marco cancelado que se saca conserva sus bits (`valueState` 89); el valor devuelto se guarda y sube la versión; `Subgraph.update` actualiza cada nodo una vez. Comparación local con el binario nativo: `CANCEL` 0 de 2.500, `INDIRECT` 0 de 1.500, sin banderas 0 de 10.000, todas las fases juntas 1 de 1.500 (semilla 1447). `ver39` en ambos lados: 34 de 36 líneas idénticas.
Prompt para Gemini: `plan/gemini/PROMPT-RONDA-VERIFICACION-d36b009.md`.

## Pendiente, en este orden
1. Auditar el informe de Gemini sobre `d36b009`.
2. Restos de `CACHED` y `ALL` (unas 10 semillas por 10.000): `valueState` 25 u 89 tras `addInput` y `mutateBody` con una fuente muerta (semillas 3362, 4057, 201456, 203523, 4787, 1740), el desalojo de entradas de la caché (893, 1164, 2675, 202580, 204017) y un contador de evaluaciones (202210).
3. Fases nuevas del fuzzer: contextos compartidos (`Graph(shared:)`), observadores (de atributo y de subgrafo, incluida la escritura de una fuente observada), y una matriz de reflexión (`Metadata.forEachField`).
4. Aristas y la diferencia #12: los datos exactos están en `ver38` (`/private/tmp/gemini-oraculo-huecos-api/results-ver38/`) y el simulador en `tools/NativeProbe/SimuladorAristas`.
5. Optimización: la creación y la liberación de subgrafos están +26 % y +32 % sobre `873b0d2` (límite del 10 %). Después, repetir las cifras de rendimiento y ponerlas en un documento aparte (el `README` ya no las lleva).

## Cómo se trabaja (para no repetir errores)
- Primero el pseudocódigo C (`tools/parity-AttributeGraph/AttributeGraph-decompiled`), después la medición de Gemini. Las explicaciones de Gemini no se aceptan sin comprobar; sí sus números, con hash, `diff -rq` de `Sources` y `Tests` y md5.
- Gemini en Carbon `medium` o más; Hydrogen no basta.
- Comparación local contra el nativo: binario `/private/tmp/gemini-fuzzer-grafo/scratch/native-debug` y una copia de la sonda enlazada al motor (el procedimiento se rehace con `GRAPH_FUZZ=1 FUZZ_FIRST=… FUZZ_COUNT=1 FUZZ_<FASE>=1`).
- Pruebas primero (rojas con la cifra del nativo), después el arreglo, y la suite completa.
- Un nodo se nombra por su posición en una tabla de páginas (`NativeOffsetTests`); la comparación de una escritura es por bytes en frío y por `==` en caliente, y el motor reproduce lo segundo.
- Subir solo cuando el dueño lo pide.

## Actualización: Gemini verificó `d36b009` (informe sobre `fc39a9e`, Carbon medium)
Integridad comprobada por mí (hash y `diff -rq` iguales; el md5 de `Tests` que pegó Gemini salió corrupto, vale el `diff`). Sin banderas 0 de 140.000; 80 operaciones 4863 y 6786. `INDIRECT`, `CANCEL`, `RESUMABLE` 0 y 0. `CACHED` 6 y 5 y `ALL` 4 y 0 (mismas semillas, sin semillas nuevas). `VALUES` da 0 en corrida continua: las semillas 500, 501, 4523, 4546, 4547, 200014 y 203506 solo aparecen en la ventana fría al empezar un proceso (efecto frío contra caliente, aceptado). Matrices y `ver24`..`ver33` como en la línea base. `ver39`: 39 de 39 líneas idénticas entre nativo y motor, incluidos `setSource` a un atributo muerto (ambos abortan) y la escritura de una fuente observada en el mismo contexto.

### Hallazgos nuevos para la próxima sesión (en orden)
1. **Error real del motor con contextos compartidos:** `Subgraph(graph: g2)` con `g2 = Graph(shared: g1)` aborta con `makeSubgraph: the parent subgraph was invalidated` (`Graph.swift` ~222): `g2.makeSubgraph()` consulta la tabla de subgrafos vacía del asa compartida y no la del grafo subyacente (`storageGraph.subgraphs`). El nativo devuelve `indTop=[g1:[],g2:[]]|cv0=16|consTop=[g1:[],g2:["src"]]|cv1=17|rEc=2`. Y `IndirectAttribute.source` es `mutating` en el motor y `nonmutating` en el nativo. Es el primer trabajo del bloque 3.
2. **`valueState` 25 u 8 u 89 vs 9 u 9 u 88** (semillas 1740, 4057, 201456, 203523, 4787, 3362): un input al que se le añade una arista con `addInput` y que se ensucia da 25 (= dirty|valueExists|0x10), el motor 9; si la fuente ya estaba sucia al hacer `mutateBody(inv=1)`, el nativo no re-propaga dirty (8) y el motor sí (9); y 3362: una regla que lee `[a4, a5]` donde `a4` invalida el subgrafo de `a5` durante la actualización da 89 y el motor 88. Leer en el C `add_input` y `mutate_body`.
3. **Caché desalojada antes en el nativo** (893, 1164, 2675, 202580, 204017) y el contador de la 202210.
4. **`ver40` (solo nativo, sin portar al motor todavía):** la regla con estado ve el input como cambiado en la re-corrida tras cancelar; una regla cancelada sin valor previo ni asignación aborta; `invalidateValue()` deja `valueState` 219 y tras cancelar 217; una arista nueva leída en una corrida cancelada se queda (y no se poda ninguna previa); con dos reglas encadenadas que cancelan, la interior corre y el marco exterior se saca sin correr; con `Subgraph.update` y varias banderas la bandera de sucio del subgrafo se limpia aunque queden reglas en 89, y un nodo cancelado puede correr dos veces si un padre lo visita. Portar estos escenarios al motor (la sonda local `scratchpad/fz2` los puede correr) y comparar línea por línea.

## Actualización: bloque 2 de Gemini (informe sobre `b65f8af`, Carbon medium; motor de `d36b009`)
Integridad comprobada (`diff -rq` igual). Qué trajo, qué es fiable y qué no:
- **`ver40` nativo contra motor: 27 de 30 líneas idénticas** (toda la cancelación con estado, aristas, dos reglas encadenadas). Las tres que difieren, en `5d`:
  1. `Subgraph.update(flags:)`: el nativo sale pronto si `(dirtyFlags del subgrafo & flags) == 0`; tras `update(2)` y `update(5)` las banderas ya están limpias y `update(7)` no barre nada aunque queden reglas en 89. El motor barre igual (ver `Graph.update(_:flags:)`).
  2. Leer a través de un `IndirectAttribute` una regla que cancela: el motor la evalúa dos veces en la misma lectura (`rEc` +2). Error real del motor en el camino de lectura indirecta.
- **Reglas de `valueState` según Gemini** (hay que confirmarlas en el C de `propagate_dirty`/`mutate`): un input al que se le añadió una arista (`addInput`) desde una **regla** (que lleva 0x10) y se ensucia recibe dirty y 0x10 (25), y si la fuente es un input recibe solo dirty (9); `mutateBody(inv:true)` solo propaga dirty a sus lectores si la regla no estaba ya sucia (8); un productor cuyo valor no cambia al releerse no limpia el dirty de sus consumidores (89 hasta que alguien los lea, 3362). **Gemini volvió a llamar al 0x10 "mainThread" correctamente esta vez.**
- **Caché (C1, explica 893, 2675, 202580, 204017, 202210):** una entrada de `cachedValue` sin consumidores (`outputs.isEmpty`) se barre en el siguiente **fallo** de `cachedValue` del subgrafo si antes hubo un `Subgraph.forEach(flags)` con `(subtreeFlags & flags) != 0`, o un `Subgraph.update(flags:)`, o una invalidación de cualquier subgrafo; un acierto no barre. Las opciones de `cachedValue` no cambian nada.
- **Caché (C2, explica 1164):** el primer `cachedValue` de un subgrafo reserva espacio en su página para la estructura del caché (cuánto, sin medir: en 203523 `a2=640` y el siguiente nodo `1148`); el motor no lo cuenta, y por eso los identificadores se desfasan.
- **`E` (solo nativo):** crear sin subgrafo actual aborta con `attempting to create attribute with no subgraph: External<Int>` (el motor ya aborta; mismo mensaje). `intersects`, `isDirty` y `update(flags:)` NO aplican la regla de contexto de `forEach` (el motor: sin comprobar). Los cinco bits de `AGCachedValueOptions` no cambian nada (el motor los ignora). El manejador del hilo principal se invoca en el hilo que lee una regla, no al escribir un input. `Attribute(type:)`: el paso de bytes a `==` depende del tiempo de construcción del layout en segundo plano (confirma la diferencia #14).
- **Lo que no acepto de Gemini:** la causa que da para `ver40 5d` línea 29/30 ("el camino indirecto vuelve a invocar la actualización") es solo una hipótesis; y para 1164 afirma identificadores sin dar la medida del espacio del caché.
### Orden para la próxima sesión
(1) doble evaluación a través de un indirecto; (2) `Subgraph.update` con salida temprana (probar con el fuzzer local); (3) barrido de la caché (C1); (4) reglas de `valueState` leyendo antes `propagate_dirty` y la mutación del cuerpo en el C; (5) espacio del caché en la página (C2).

### Intento fallido (no está en el repositorio)
Salida temprana de `Subgraph.update(flags:)` cuando `(dirtyOwnFlags | dirtyDescendantFlags) & flags == 0`: la prueba de `ver40 5d` pasaba, pero la comparación local contra el nativo dio **10 diferencias** en las semillas 0 a 4999 sin banderas (antes 0), así que se revirtió (regla de regresión 3). La condición del nativo no es solo esa: hay que leer en el C `Subgraph::update` (`18a87fffc`) qué banderas mira (las del subgrafo o las de cada hijo, y cuándo se limpian) antes de volver a intentarlo.
