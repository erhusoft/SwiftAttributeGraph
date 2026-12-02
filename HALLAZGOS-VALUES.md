# Hallazgos: diferencias de VALUES (`Double`) frente al nativo

Estado: **investigación en curso**. No hay cambio de código integrado. `gpt/continuacion` no cambió.

## 1. Clasificación de las 173 semillas de VALUES que difieren

Método: un proceso por semilla, 40 operaciones, debug, rangos 0–4999 y 200000–204999 (`results-valall`).

- **75 con escritura de cero previa** (`val_wr` de `0.0` o `-0.0` antes de la primera diferencia); 72 de ellas con `-0.0`.
- **98 sin escritura de cero visible**. Todas empiezan en un `val_rd` de un valor `Double` recién creado, con un `val_new` y un `ns` antes.
- En las 173, la diferencia es **sólo en el contador `ec=`**: ningún valor observado cambia (script de clasificación).

## 2. Origen del cero inicial

En `tools/GraphContinuationProbe/Sources/Probe/GraphFuzzerExt.swift` (línea 364), todo `Double` del generador se crea con `Attribute(value: 0.0)`. Por eso el cero inicial está en las 173 semillas, aunque la traza no lo muestre como escritura.

## 3. Experimentos (sobre las 173 semillas, sin integrar)

| Variante | Coinciden con el nativo | Notas |
|---|---:|---|
| Guardar `-0.0` sobre `0.0` (sólo cero de signo) | 66 | Rompe 7 pruebas: 12 incidencias, todas de política de comparación (`ComparisonPolicyTests`, etc.). |
| Guardar toda escritura igual | 154 | Rompe la política por defecto (R8, R9). Techo de la hipótesis. |
| Descartar `-0.0` sobre valor igual | 0 | Empeora: el nativo sí guarda el `-0.0`. |
| Comparar `Double` por bits | 66 | Mismo resultado que sólo el signo. Las 98 sin cero no cambian. |

Las 98 sin cero no se resuelven con ninguna variante de escritura.

## 4. Lectura del C decompilado (macOS 15.8.3)

- `AG::Graph::value_set` → `value_set_internal`: si el tipo coincide y el layout está, llama a `LayoutDescriptor::compare`; si `LayoutDescriptor::fetch` devuelve `1` (sin layout), compara con puntero nulo.
- `LayoutDescriptor::compare` (`misc/18a8794bc_compare.c`): sin layout compara **bytes** en bloques de 8; con layout, llama a `Compare::operator()`.
- `LayoutDescriptor::Builder::should_visit_fields` (`misc/18a87cf84_should_visit_fields.c`, línea ~18): si `TypeDescriptorCache::fetch` devuelve `1` para el tipo, añade un `add_field` (un `DataItem`, bloque de **bytes**) y no visita campos. Un `Double` cae aquí, así que se compara por bytes aun con layout listo.

Consecuencia: en el nativo, un input `Double` escrito con `Attribute(value:)` se compara por bytes. El motor lo compara con `==`.

## 5. Escenarios mínimos (nativo y motor, 3 repeticiones donde aplica)

- **Regla `-x` con entrada `0.0`**: ambos `-0.0`. Escribir `0.0` de nuevo: ambos sin cambio.
- **Escribir `-0.0` sobre `0.0` (entrada nueva)**: nativo guarda `-0.0`, motor guarda `0.0`. La regla: nativo `0.0` (se recalcula), motor `-0.0` (queda vieja).
- **`1.0` → `0.0` → `-0.0`** (tipo ya escrito antes): nativo guarda `-0.0` y recalcula; motor no. **Diferencia también en caliente.** Contradice la conclusión previa de `DISENO-M2.md` (caliente = `==`) para inputs de `Attribute(value:)`; `@State` es otra ruta y no está comprobada aquí.
- **Regla que lee una entrada `0.0` y se escribe `1.0`**: ambos evalúan igual (contador 1 → 2).
- **Regla que lee una entrada `0.0`, dos lecturas**: ambos evalúan 1 vez.

## 6. Qué falta

- **Las 98 semillas sin cero**: el mínimo de la regla con contador no las reproduce. Su patrón es un `ns` (cambio de namespace o subgrafo) antes del `val_rd` que difiere. Siguiente prueba: crear la regla en un subgrafo y leerla desde otro contexto.
- **Las 9 semillas con cero** que siguen distintas con la comparación por bits.
- **Decisión del dueño**: si la comparación de inputs `Double` cambia a bits (la ruta del nativo), y qué pasa con `@State` (`DISENO-M2.md`, opción A).

## 7. Herramientas (temporales, ya eliminadas)

- Worktrees temporales de `gpt/continuacion` para cada experimento; todos eliminados. Repo principal sin cambios salvo `COVERAGE.md` (de otra sesión).
- Escenarios mínimos en el escratchpad (`zero-scn`, `rule-scn`, `count-scn`): sondas nativas compiladas con el mismo comando de `build.py`, y motor con un paquete que apunta a `AttributeGraph`.

## 8. Prueba: entrada y regla en subgrafos distintos

Escenario: entrada `Double` en un subgrafo, regla `x*2` en otro, lectura, escritura `1.0`, lectura, segunda lectura.
Nativo y motor coinciden exactamente: `0.0` (1 evaluación); `2.0` (2 evaluaciones tras escribir); segunda lectura igual.
Conclusión: el cambio de subgrafo **no** reproduce la diferencia de contador de las 98 semillas.

## 9. Prueba: actualización de subgrafo entre lecturas

Escenario: entrada y regla en el mismo subgrafo; lectura; `update(flags: .all)` del subgrafo; escritura `1.0`; lectura; segunda lectura.
Nativo y motor coinciden exactamente (`0.0`/1; `2.0`/2; segunda lectura igual).
Conclusión: la actualización de subgrafo **no** reproduce la diferencia de contador. La operación `up` aparece en 91 de las 98 semillas, pero por sí sola no basta.

## 10. Correccion: las 98 semillas sin cero no son de Double

Revisión de las trazas (`results-valall`): las 98 semillas sin escritura de cero **no son sólo de `Double`**. Sus valores creados son sobre todo de tipo `arr`, que en el generador es `Attribute(value: [1, 2])` (`GraphFuzzerExt.swift`, línea 385), y aparecen también junto con `pair`, `opt`, `enm` y `str`.

La clasificación anterior (98 sin cero = "lectura de Double recién creado") era incorrecta. El grupo es en realidad de arrays (y quizá otros tipos no escalares).

## 11. Idea para probar

En el nativo la comparación depende del tipo: para `Double` (escalar) es por bytes (sección 4). Para `Array`, `==` compara elementos, mientras que la comparación por bytes compara la estructura interna (referencia al buffer). Dos arrays con el mismo contenido pueden tener bytes distintos.

Hipótesis: el nativo compara `Array` por bytes, y el motor por `==`, así que escribir un array igual cuenta como cambio en el nativo y no en el motor.

Prueba mínima propuesta: entrada `Attribute(value: [1, 2])`, escribir otro `[1, 2]`, leer un dependiente y contar evaluaciones en ambos lados.

## 12. Resultado: escritura igual de un Array

Escenario mínimo: entrada `Attribute(value: [1, 2])`, dependiente que cuenta evaluaciones, escritura de otro `[1, 2]`, segunda lectura.
- **Nativo:** la escritura igual recalcula el dependiente (evaluaciones 1 → 2).
- **Motor:** no recalcula (evaluaciones 1 → 1).

Confirma la hipótesis de la sección 11: para `Array` el nativo compara por bytes (la estructura), y el motor por `==`. Es una diferencia de política distinta a la de `Double`, y explica el grupo de 98 semillas no escalares.

## 13. Cómo el nativo elige el modo de comparación

- `AG::LayoutDescriptor::_AGOverrideComparisonForTypeDescriptor` (`tools/parity-AttributeGraph/AttributeGraph-decompiled/core_api/18a897ed8__AGOverrideComparisonForTypeDescriptor.c`): tabla de **sobrescritura** por descriptor de tipo. Es la vía explícita de la API, no el modo por defecto.
- Modo por defecto: los dos bits bajos de los indicadores de tipo (`AGAttributeTypeFlags`). `0` = bitwise (bytes). Documentado en `AttributeGraph/Sources/SwiftAttributeGraph/Rule/AttributeTypeFlags.swift`.
- Inferencia: un `Array` sin sobrescritura usa el modo por defecto, bitwise, lo que encaja con la sección 12. **No verificado**: el valor exacto de los bits para `Array` lo fija el constructor de metadatos del tipo; no lo he leído.

## 14. Resultado: comparar por bytes todas las escrituras de inputs

Experimento (worktree temporal, sin integrar): en `NodeBox.store`, sustituir `type.isEqual` por `bitwiseEqual` (bytes) para todos los tipos. Sobre las 173 semillas de VALUES con diferencias:

| Grupo | Igual al nativo | Distinta |
|---|---:|---:|
| Con escritura de cero previa | 73 | 2 |
| Sin escritura de cero | 96 | 2 |

Total: **169 de 173**. Incluye el grupo de arrays (sección 12) y el de ceros de signo (secciones 3 y 14).

Esto apoya que el nativo compara los inputs de `Attribute(value:)` por bytes, para cualquier tipo, y que el motor usa `==`. Son pendientes antes de aceptarlo:
- La suite completa (esperable: fallarán pruebas que fijan la política de `==`).
- La compuerta de rendimiento (comparar bytes en cada escritura).
- La ruta `@State` (`DISENO-M2.md`), que no se probó aquí.
- Las 4 semillas que siguen distintas.

## 15. Tipos probados contra el nativo (escritura de un valor igual a través de `Attribute(value:)`)

| Tipo | Nativo | Motor |
|---|---|---|
| `String` corto | sin cambio | sin cambio |
| `String` largo (40), otro buffer, mismo contenido | **recalcula** | sin cambio |
| `Int` | sin cambio | sin cambio |
| struct `Equatable` | sin cambio | sin cambio |
| struct trivial | sin cambio | sin cambio |
| clase, instancia nueva con mismo contenido | **recalcula** | **recalcula** |
| struct con `==` propio (13 igual que 3) | **recalcula** | sin cambio |
| `Array` con mismo contenido | **recalcula** | sin cambio |
| `Double` `0.0` → `-0.0` | **recalcula** | sin cambio |

Conclusión: el nativo compara los inputs por bytes en todos los tipos probados, y el motor por `==`. Donde coinciden (tipos sin buffer ni `==` propio) no se ve la diferencia.

Pendiente: la vía `@State` (`DISENO-M2.md`) no se probó aquí.

## 16. Pendiente para cuando haya margen

Lo que falta probar, en orden:

1. **Vía `@State`** (`DISENO-M2.md`): escribir un valor igual a un `@State` dentro de una vista real, con el arnés de `SwiftUIPairTests` contra el nativo. Hay que comprobar si se compara por `==` (como se midió) o por bytes (como en `Attribute(value:)`). Es la pieza que decide si la regla por bytes puede ser global o sólo para `Attribute(value:)`.
2. **Vía environment** (`ValuePolicy.environment`): misma comprobación.
3. **Las 4 semillas de VALUES** que siguen distintas con comparación por bytes (2 con cero, 2 sin cero): identificar su causa.
4. **La suite**: las 103 incidencias de la comparación por bytes son pruebas que fijan `==`. Hay que decidir, con la medición nativa de cada vía, cuáles se reescriben y cuáles se mantienen.
5. **Rendimiento**: medir el coste de comparar bytes en cada escritura con la compuerta de 152 ms.
6. **Decisión del dueño**: la política final por vía de escritura.

## 17. Lo que probablemente malinterpretamos (condiciones del motor)

- `Attribute(value:)` crea el input con `.comparison(.equatableAlways)` (`AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`, línea 26). Esa política se midió en **macOS 15.7.9** con `compareValues` (la función), **no** con la escritura de un input.
- Nuestra medición (15.8.3, escritura de input con `Attribute(value:)`) da **bytes** para todos los tipos probados. La política del input se tomó de otra función y otra versión.
- Otras condiciones que cambian la comparación:
  - `makeInput` por defecto: `.viewValue` (por campos; `==` en `Equatable`, bytes en trivial). Distinto de `Attribute(value:)`.
  - Atributos de offset: `isEqual: ==` (`Attribute/Graph+OffsetAttribute.swift`).
  - Aristas parciales: `edgeComparators` (`Update/Graph+EdgePartialCompare.swift`).
- Por confirmar: el modo exacto que fija el nativo al crear un input con `Attribute(value:)` en 15.8.3 (opciones del input), en vez de asumir el de `compareValues`.

## 18. Confirmación por comportamiento (sin depender del C)

Casos medidos contra el nativo (15.8.3), escritura de input con `Attribute(value:)`:
- Struct con `==` propio (`13` igual que `3`): recalcula. Descarta `equatableAlways` (usaría ese `==`).
- `Double` `0.0` → `-0.0`: recalcula. Descarta `equatableAlways` (usaría `==`).
- `Array` y `String` largo con mismo contenido: recalculan. Descarta `equatableUnlessPOD` (usaría `==` para tipos no triviales).

Solo `bitwise` coincide en todos. Conclusión: el nativo usa comparación por bytes para inputs creados con `Attribute(value:)`, y el motor usa `equatableAlways`. Confirmado por comportamiento. Pendiente: suite con ese cambio y decisión sobre las pruebas que fijan `equatableAlways`.

## 19. Corrección candidata: `Attribute(value:)` con comparación bitwise

Cambio (una línea, `AttributeGraph/Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`): `graph.makeInput(value, comparison: .comparison(.bitwise))` en lugar de `.equatableAlways`.

Resultados (worktrees temporales, sin integrar):
- **Suite completa (debug)**: 895 de 895, sin incidencias.
- **VALUES (173 semillas con diferencias)**: 169 iguales al nativo, 4 distintas.
- **Experimento de bytes en todas las escrituras** (sección 14): 169 de 173, pero con 103 incidencias en la suite. La corrección acotada logra lo mismo sin romper pruebas.

Pendiente antes de integrar:
- Compuerta de rendimiento (152 ms) con el cambio.
- Vías `@State` y environment: no cambian con esta corrección.
- Las 4 semillas que siguen distintas.
- Decisión del dueño.

## 20. Semillas de VALUES que siguen distintas con la corrección de Attribute(value:)

Con la corrección (`bitwise` en `Attribute(value:)`), 4 de las 173 siguen distintas. En todas el valor observado coincide; sólo cambia el contador `ec=`:

| Semilla | Divergencia | Nativo | Motor corregido | Operación previa |
|---|---|---:|---:|---|
| 1234 | `val_rd:v0` (paso 38) | ec=2 | ec=3 | `val_rd:v2` (paso 37) |
| 3067 | `val_rd:v2` (paso 39) | ec=1 | ec=2 | `nsr:a8` (paso 38) |
| 203700 | `val_rd:v1` (paso 26) | ec=1 | ec=2 | `ni:a1=15` (paso 25) |
| 204757 | `val_rd:v0` (paso 25) | ec=2 | ec=3 | `val_new:v3(enm)` (paso 24) |

En dos el motor evalúa más veces, y en otras dos también, con operaciones previas distintas: no parece una sola causa. Pendiente revisar cada una (traza completa y contexto de la regla).

## 21. Compuerta de rendimiento con la corrección de Attribute(value:)

Release, `HotReadPerformanceTests`, worktree temporal con `Attribute(value:)` en `bitwise`:
- Lectura de input: 141,0 ms (10 M lecturas).
- Lectura de regla: 143,6 ms (10 M lecturas).
- Límite de la compuerta: 152,25 ms (145 + 5 %). **Pasa.**

El cambio sólo afecta a la creación del input, no a la lectura caliente. Pendiente: integrarlo y corregir los comentarios de `Attribute+AppleCreation.swift` y `External.swift` (ver `PENDIENTE-COVERAGE-GPT.md`).

## 22. Campaña completa con el commit 4d4a7e8 (bitwise en Attribute(value:))

Un proceso por semilla, 40 operaciones, 5.000 semillas por rango, contra el nativo 15.8.3.

| Fase | Rango 0–4999 | Rango 200000–204999 |
|---|---|---|
| DEFAULT, INDIRECT, RESUMABLE, CANCEL, ALL | 0 | 0 |
| CACHED | `1164` | `203605`, `203892` (autorizadas) |
| VALUES | 28 | 17 |

En VALUES, de las 173 semillas que difería el motor original, **161 ya coinciden**. Pero **33 semillas nuevas** difieren ahora y antes coincidían: `53, 136, 237, 264, 1306, 1390, 1548, 2062, 2231, 2359, 2846, 3016, 3454, 3619, 3866, 4070, 4447, 4469, 4824, 4840, 200168, 200761, 201840, 202368, 202386, 203037, 203189, 203323, 203561, 203739, 203796, 203965` (además de `1164`, que es de CACHED).

Esas 33 son **regresiones** frente al motor anterior. La causa más probable es el cambio a bitwise en `Attribute(value:)`, porque la prueba anterior sólo comprobó las 173 semillas con diferencias y no las demás. Pendiente: analizar la primera divergencia de una o dos de las nuevas y decidir si el cambio se acota más (por ejemplo, sólo a los casos medidos) antes de subir nada.

## 23. Primeras divergencias de semillas nuevas tras 4d4a7e8

Se reconstruyeron los fixtures nativo y motor desde el commit `4d4a7e8`, en macOS 15.8.3 (24H241), arm64, y se compararon semillas aisladas con `compare.py` (40 operaciones, proceso por lado). Los logs quedan en `/private/tmp/ag-values-investigation-{debug,release}/results/`.

| Semilla | Configuración | Primera línea distinta | Clasificación |
|---|---|---|---|
| 53 | Debug y Release | Operación 21, `val_rd:v1(out=0,ec=1)` nativo vs `ec=2` motor; valor igual. La entrada `v1` es `Double`; operaciones 12 y 20 escriben `-0.0` y `0.0`. | Solo contador: el motor vuelve a evaluar la regla en la lectura de la operación 21. |
| 136 | Debug | Operación 22, `val_rd:v0(out=3,ec=1)` nativo vs `ec=2` motor; valor igual. `v0` es `Array`; se escribió `n0`, luego `n2`, y la operación 15 vuelve a escribir `n2`. | Solo contador: evaluación adicional en la lectura de la operación 22. En Release no se reprodujo diferencia. |
| 237 | Debug y Release | Operación 29, `val_rd:v0(out=0,ec=1)` nativo vs `ec=2` motor; valor igual. `v0` es `Double`; se escribió `0.0`, `-0.0` en la operación 23 y `0.0` en la operación 30. | Solo contador: evaluación adicional observada en la lectura 29, antes de la escritura de la operación 30. |

**Causa comprobada a nivel de cambio:** se construyó una copia temporal del padre `4d4a7e8^` y se repitieron las mismas semillas contra el mismo fixture nativo. El padre usa `equatableAlways` en `Attribute(value:)` y coincide con el nativo en 53, 136 y 237 en Debug y Release. El candidato `4d4a7e8`, que cambia esa política a `bitwise`, reproduce las diferencias de Debug en las tres; en Release reproduce 53 y 237, mientras 136 coincide. Como el commit candidato solo modifica `Attribute+AppleCreation.swift`, el cambio a `bitwise` es la causa del conjunto de regresiones en estas trazas, no una diferencia independiente de otra parte del motor.

Las primeras divergencias continúan siendo exclusivamente `ec=`: op 21 en 53, op 22 en 136 y op 29 en 237; los valores observados coinciden. Las escrituras previas relevantes son `v1=0.0` en op 20 para 53, `v0=n2` en op 15 para 136, y `v0=-0.0` en op 23 para 237. La evidencia no incluye un volcado byte a byte de los buffers en cada escritura, así que identifica la política causal por control de commit, pero no demuestra qué byte o decisión interna individual ocasiona cada evaluación extra. La diferencia de Debug/Release de 136 queda reproducida por el control: el padre coincide en ambas, el candidato solo difiere en Debug.

**Propuesta acotada, sin implementar:** no revertir globalmente a `equatableAlways`, porque eso también revierte las 161 correcciones. Mantener `bitwise` solo donde el comportamiento nativo fue medido y confirmado, y conservar la política anterior en rutas/tipos sin evidencia. Antes de elegir el despacho por tipo, clasificar los 161 aciertos y las 33 regresiones por tipo y escritura causante, y ejecutar ambas listas con cada candidato. Esta selección es una propuesta de experimento, no una garantía ya probada: dado que las regresiones incluyen `Double` (tipo cuyo comportamiento por bytes se confirmó en la sonda mínima), puede ser necesario conservar la comparación bitwise y corregir la invalidación/evaluación adicional aguas abajo en esas secuencias. No hay todavía una política selectiva que se haya demostrado que mantenga los 161 aciertos y elimine las 33 regresiones.

**Comandos ejecutados:**
- `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-investigation-debug --configuration debug` — compiló binarios nativo y motor; metadatos identifican engine HEAD `4d4a7e8`, macOS 15.8.3, build 24H241.
- `python3 tools/GraphContinuationProbe/compare.py ... --phases VALUES --starts 53 136 237 --count 1 --workers 1` — Debug reprodujo las tres divergencias.
- `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-investigation-release --configuration release` — compiló ambos binarios desde `4d4a7e8`.
- El mismo `compare.py` en Release — divergieron 53 y 237; 136 coincidió.
- Control causal temporal: `git archive 4d4a7e8^` en `/private/tmp/ag-values-parent-control/AttributeGraph`, copia del fixture `GraphContinuationProbe`, y `build.py --configuration debug` y `--configuration release`; `compare.py` contra el mismo binario nativo para VALUES 53, 136 y 237. El padre coincidió en las tres semillas en ambas configuraciones; el candidato presentó el patrón descrito arriba.
- `git show 4d4a7e8^:Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift` — confirma que el constructor anterior usaba `.equatableAlways`; inspección de `compare.py --help` confirma que este script no tiene opción `--baseline`.

No se modificó código ni se añadió prueba; las divergencias observadas son solo de `ec=`, no de valor. El control del padre se compiló en una copia bajo `/private/tmp`; no se alteró la rama de trabajo.

## 24. Medición de políticas SwiftUI en macOS 15.8.3

Se repitieron casos discriminantes del harness `tools/parity-AttributeGraph/Compare` usando SwiftUI real en macOS **15.8.3 (24H241), arm64**, tres ejecuciones por sitio en el mismo proceso. Se contó el `body` de una vista hija, un lector de environment y la vista que contiene `@State`. Resultados frío/caliente/caliente; `ejecuta` y `salta` describen conteos de cuerpo observados, no la política interna del binario.

| Caso | `viewValue` | `environment` | `stateWrite` |
|---|---|---|---|
| `Double` 0.0 → -0.0 | ejecuta / ejecuta / ejecuta | ejecuta / salta / salta | salta / salta / salta |
| `[Int]` mismo buffer | salta / salta / salta | salta / salta / salta | salta / salta / salta |
| `[Int]` reconstruido igual | ejecuta / salta / salta | salta / salta / salta | ejecuta / salta / salta |
| `String` largo igual en otro buffer | ejecuta / salta / salta | ejecuta / salta / salta | ejecuta / salta / salta |
| `Equatable` trivial ignora campo cambiado | ejecuta / ejecuta / ejecuta | ejecuta / salta / salta | salta / salta / salta |
| `Equatable` trivial siempre falso, bytes iguales | salta / salta / salta | salta / salta / salta | salta / ejecuta / ejecuta |
| `Equatable` trivial siempre verdadero, bytes distintos | ejecuta / ejecuta / ejecuta | ejecuta / salta / salta | salta / salta / salta |
| `Int` igual / distinto (control) | salta×3 / ejecuta×3 | salta×3 / ejecuta×3 | salta×3 / ejecuta×3 |

### Lo que estos datos establecen

- Los sitios tienen comportamiento distinto. `Double` 0.0→-0.0 se observa como cambio de `viewValue`, y como igualdad caliente en `environment` y `@State`.
- En los tipos triviales personalizados, el sitio de vista no sigue el `==` propio: decide según bytes. `@State` caliente sí coincide con el `==` propio en los dos controles adversarios.
- Environment coincide con `@State` en los casos calientes observados, pero puede hacer una evaluación fría adicional para cero de signo, String largo y structs con `==` propio. No se generaliza la coincidencia a tipos no medidos.
- Para Array reconstruido y String largo en otro buffer, hay una evaluación inicial extra en `viewValue` y `@State`; las dos posteriores saltan. Esto confirma la necesidad de separar estado frío y caliente.
- El `==` de este harness cuenta ejecuciones de `body`; no identifica qué rutina de comparación interna de SwiftUI/AttributeGraph causó cada conteo.

### Entorno y comando

El manifiesto guardado de `tools/parity-AttributeGraph/Compare` apuntaba a un paquete `tools` eliminado. Se copió el harness sin cambios de fuentes a `/private/tmp/ag-policy-native-probe` y se ajustó solo su manifiesto temporal para depender del paquete local `AttributeGraph`. Build Release: `xcrun swift run --disable-sandbox --scratch-path /private/tmp/ag-policy-scratch -c release --package-path /private/tmp/ag-policy-native-probe Compare 'Double 0.0 -> -0.0'`, con Xcode 26.2 / Swift 6.2.4, `SAG_REPS=3`; filtros restantes se ejecutaron sobre el binario generado con el mismo número de repeticiones. `sw_vers`: macOS 15.8.3, build 24H241; arquitectura arm64.

**Pendiente:** medir valores compuestos representativos que contengan campos mixtos (`Double` + referencia/`String`), optionals, tuplas y enums en esta versión, y separar una aplicación de prueba interactiva de los conteos del harness. Estos datos revisan casos anteriores de 15.7.9, pero no ratifican toda H3 ni todas las conclusiones de `DISENO-M2.md`. No se cambió el motor ni se ejecutaron suites.

### Ampliación R5 de la matriz de políticas (macOS 15.8.3)

La matriz R5 amplió la medición a 17 escenarios compuestos en los tres sitios, con tres reemplazos por escenario (frío/caliente/caliente). Incluyó structs mixtos y anidados, structs triviales no `Equatable`, `Equatable Mixed`, `Double?`, enum con payload `Double`, tuplas, closures, `Any` y `any Equatable`. Resultados nativos completos: `/private/tmp/ag-policy-r5-macos-15.8.3.log`; detalle resumido en `ESCENARIO-OBSERVABLE-STATE.md`.

La matriz confirma que no se debe asignar una sola regla a los tres sitios: varios valores iguales producen una ejecución en frío y ninguna en las dos actualizaciones calientes, mientras que `@State` y `viewValue` difieren en controles con `==` adversario. `environment` mostró una ejecución fría para numerosos valores que luego suprimieron la actualización caliente. `Any` y `any Equatable` también ejecutaron una vez en frío y saltaron en caliente en los tres sitios. Estas son observaciones de `body`, no identificación de las funciones internas de comparación.

**Comando:** `SAG_REPS=3 /private/tmp/ag-policy-scratch/arm64-apple-macosx/release/Compare 'R5'`; macOS 15.8.3 (24H241), arm64; tres repeticiones por escenario; salida de proceso exitosa. No hubo cambios ni pruebas del motor. Sigue pendiente ejecutar la matriz completa de `DISENO-M2.md` con controles adicionales y separar los efectos de actualización fría del mecanismo de comparación subyacente.

## 25. Inspección del binario SwiftUI: `@State` y environment

Inspección estática del runtime **macOS 15.8.3 (24H241), arm64**. UUID consultados con `xcrun dyld_info -uuid`: SwiftUI `5C72517F-A892-3DA7-802E-A46CBD12E462`, SwiftUICore `6890D0C7-F5AE-3146-AB4C-9C73CC20DC72` y AttributeGraph `B8871E2F-044F-31C5-944E-9655E0979E9A`.

### `@State`

- `xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/SwiftUICore` ubica `State._makeProperty` en el offset `0x008A6338`; su thunk desensamblado está en `0x1E78C5338` y salta a la especialización `0x1E78C5A48`.
- En `0x1E78C5A88–0x1E78C5A90`, la especialización obtiene metadata y la witness table de `AttributeGraph.External<Void>`. En `0x1E78C5AB4` carga `w2 = 0x10`, que es el argumento `flags` del inicializador, **no** el modo de comparación. En `0x1E78C5AC4` llama a `Attribute.init(body:value:flags:update:)`, y en `0x1E78C5ACC` crea el weak attribute de señal.
- La implementación nativa de `External.comparisonMode`, en AttributeGraph `0x1B1A7C298`, ejecuta `mov w0, #0x3; ret` (`0x1B1A7C29C`). El header consultado con `rg` en `/private/tmp/sag-native-interfaces/AttributeGraph.framework/Headers/AGComparison.h` asigna raw `3` a `AGComparisonModeEquatableAlways`. La especialización de `State` pasa la witness de `External<Void>` al inicializador de atributo; por tanto, **el atributo-señal creado por esta ruta tiene modo `EquatableAlways` (raw 3)**. El literal `0x10` del callsite no es ese modo.
- Límite: esto identifica el modo del atributo-señal `External<Void>`. No demuestra por sí solo que el valor almacenado en `@State` use ese mismo modo; el cuerpo observable y su actualización pueden tener otra ruta.

### Environment

- `dyld_info -exports` ubica `Environment._makeProperty` en el offset `0x00675E58` (thunk `0x1E7694E58`, especialización `0x1E76961B0`) y `EnvironmentValues.setValue` en `0x00688928` (thunk `0x1E76A7928`, implementación `_set` en `0x1E76A792C`).
- La especialización de `_makeProperty` construye `EnvironmentBox` y lo añade al `DynamicPropertyBuffer`; `_set` opera sobre `PropertyList` y el tracker de environment. En los tramos desensamblados no aparece un callsite que cree el atributo-valor con un `AGComparisonMode` constante ni una consulta explícita a `comparisonMode` que permita identificar el modo de comparación del valor de environment.
- **Resultado: política interna de comparación de environment no confirmada por este binario.** La matriz observable de §24 no basta para inferirla.

### Contraste con `SwiftUICore` y comandos

En `SwiftUICore/Sources/SAGCore/Views/State.swift:39–46`, el motor local crea la señal mediante `makeRule({ () }, comparison: .stateWrite)` y un atributo de versión `UInt64` mediante `.equatableAlways`. Esas son las políticas declaradas por el motor local; no son el mismo dato que la señal nativa `External<Void>` de arriba. El comportamiento medido de `@State` en §24 tampoco identifica directamente la política de su señal interna.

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

No se pudo extraer una copia física de SwiftUI: `dyld_shared_cache_util` no está disponible en el entorno y `SwiftUI.framework/Versions/A/SwiftUI` no existe como archivo local. `dyld_info` sí resolvió exports, UUID y desensamblado del contenido del cache a través del enlace `/System/Library/Frameworks/SwiftUI.framework/SwiftUI`; por ello el informe cita las direcciones decodificadas, pero no afirma haber extraído el Mach-O. No se cambió el motor ni SwiftUICore y no se ejecutaron pruebas.

## 26. Comparación del valor escrito por `@State`

Inspección estática del runtime **macOS 15.8.3 (24H241), arm64e**. UUID: SwiftUI `5C72517F-A892-3DA7-802E-A46CBD12E462`, SwiftUICore `6890D0C7-F5AE-3146-AB4C-9C73CC20DC72` y AttributeGraph `B8871E2F-044F-31C5-944E-9655E0979E9A` (`xcrun dyld_info -uuid <framework>`).

### Ruta de escritura y comparación nativa

- `xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore | rg 'StateV12wrappedValuexvs'` ubica el setter exportado de `State.wrappedValue` en offset `0x008A5BF8`. El desensamblado del shared cache, `xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore`, muestra su implementación en `0x1E78C4BF8`, que llama a la especialización `0x1E78C5B98`.
- En `0x1E78C5B98–0x1E78C5BD8`, la especialización obtiene `storage.location`; si existe, despacha el método `set` mediante su witness table (`ldr [..,#0x80]` en `0x1E78C5BC4`, llamada indirecta en `0x1E78C5BD8`). Esto concuerda con `State.wrappedValue` de `SwiftUICore/Sources/SAGCore/Views/State.swift:20–26`, que delega la escritura a `storage.location?.set(newValue)`.
- La implementación concreta `StoredLocationBase.set(_:transaction:)` está en `0x1E778C120`. La exportación de SwiftUI da offset `0x0076D120` (`xcrun dyld_info -exports ... | rg 'StoredLocationBaseC3set_11transaction'`). Durante la escritura, la ruta pasa por el closure de comparación `0x1E778C7BC`, llamado desde `0x1E778C2CC` en `StoredLocationBase.set`.
- En ese closure, `0x1E778C85C` carga `w8 = 3` y `0x1E778C860` guarda ese valor como opciones. Luego, `0x1E778C87C–0x1E778C89C` prepara y ejecuta el adapter Swift `AttributeGraph.compareValues(_:_:options:)`. Por tanto, **la comparación del valor anterior y el nuevo sí queda confirmada**: el modo solicitado es raw `3`, `EquatableAlways`, no comparación bitwise. La identificación del modo usa el enum de `AGComparison.h`, consultado con `cat /private/tmp/sag-native-interfaces/AttributeGraph.framework/Headers/AGComparison.h`.
- En el adapter de AttributeGraph, `0x1B1A79230` combina las opciones recibidas con `0x100` (`CopyOnWrite`) y `0x1B1A79234` llama a `_AGCompareValues`. El header define los bits bajos `3` como `EquatableAlways` y `1 << 8` como `CopyOnWrite`; así, las opciones efectivas son `0x103`. El `0x100` adicional no cambia el modo de comparación.

### Contraste con el motor y las mediciones observables

- El motor local declara `ValuePolicy.stateWrite` en `AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ValuePolicy.swift`; `ValueComparator` lo implementa como `ComparisonPlan.Mode.state`. Esa política aplica `==` a los valores/hojas `Equatable` (también triviales), y usa comparación por bytes para hojas sin comparación `Equatable` aplicable. No es una llamada directa al modo nativo `EquatableAlways`, aunque ambas rutas usan igualdad `Equatable` en los casos medidos.
- `docs/AttributeGraph/ESCENARIO-OBSERVABLE-STATE.md` reporta que, en los controles calientes probados, `@State` sigue el `==` del tipo: el cero con signo se considera igual; un `Equatable` cuyo `==` siempre devuelve `false` produce actualización; uno que ignora un campo puede suprimirla. Eso concuerda con la ruta nativa confirmada, pero **no demuestra equivalencia universal** para todos los tipos compuestos, campos sin `Equatable`, padding o representaciones especiales.
- Esto analiza la comparación del valor almacenado por `@State`, no la señal `External<Void>` de §25. La señal tenía su propio `comparisonMode` raw `3`; esta sección confirma por separado que el setter del valor también usa `compareValues` con opciones cuyo modo es raw `3`.

### Comandos y límites

Comandos usados (todos de lectura/desensamblado; no se ejecutaron pruebas):

```bash
xcrun dyld_info -uuid /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore /System/Library/PrivateFrameworks/AttributeGraph.framework/Versions/A/AttributeGraph
xcrun dyld_info -exports /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore | rg 'StateV12wrappedValuexvs'
xcrun dyld_info -exports /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI | rg 'StoredLocationBaseC3set_11transaction'
xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI > /private/tmp/ag-state-write-swiftui-disassembly.txt
xcrun dyld_info -disassemble /System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore > /private/tmp/ag-state-write-swiftuicore-disassembly.txt
xcrun dyld_info -disassemble /System/Library/PrivateFrameworks/AttributeGraph.framework/Versions/A/AttributeGraph > /private/tmp/ag-attrgraph-disassembly.txt
```

SwiftUI reexporta SwiftUICore (`xcrun dyld_info -linked_dylibs /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI`), por eso la implementación Swift del setter se localiza en el desensamblado de SwiftUICore. Las direcciones corresponden al contenido del dyld shared cache; no se afirma haber extraído un Mach-O independiente. No se modificó código ni se ejecutaron suites o benchmarks.

## 27. Regresiones de VALUES tras `4d4a7e8`: revisión de tres semillas

Se revisaron las semillas 53, 136 y 237 con el control padre/candidato ya registrado en §23. El control exportó el padre `4d4a7e8^` y el fixture a `/private/tmp/ag-values-parent-control/AttributeGraph`, los compiló con `tools/GraphContinuationProbe/build.py` en Debug y Release, y usó `compare.py` contra el mismo nativo. El padre coincidió en las tres semillas en ambas configuraciones; el candidato `4d4a7e8` reprodujo las divergencias descritas abajo. El diff de `4d4a7e8^..4d4a7e8` cambia la política de `Attribute(value:)` de `.equatableAlways` a `.bitwise` en `Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`.

| Semilla | Configuración con diferencia | Primera divergencia nativo vs motor | Clasificación y operación |
|---|---|---|---|
| 53 | Debug y Release | op 21: `val_rd:v1(out=0,ec=1)` vs `ec=2`; el valor observado es igual. | Solo contador. La divergencia aparece al leer `v1` en op 21; las escrituras relevantes registradas son `-0.0` en op 12 y `0.0` en op 20. |
| 136 | Debug; Release coincide | op 22: `val_rd:v0(out=3,ec=1)` vs `ec=2`; el valor observado es igual. | Solo contador. La divergencia aparece al leer `v0` en op 22; el registro de §23 identifica `v0` como `Array` y una escritura igual en op 15. |
| 237 | Debug y Release | op 29: `val_rd:v0(out=0,ec=1)` vs `ec=2`; el valor observado es igual. | Solo contador. La divergencia aparece al leer `v0` en op 29; la escritura previa relevante es `-0.0` en op 23. La escritura de op 30 ocurre después de esa primera diferencia. |

**Causa y alcance de la evidencia.** El control padre/candidato atribuye causalmente el conjunto de regresiones a `4d4a7e8`: el padre no las presenta y el candidato sí; el commit cambia únicamente la política de creación de `Attribute(value:)`. Por tanto, la causa a nivel de cambio es `.bitwise` en esa vía. Las tres divergencias son de evaluación adicional (`ec=`), no de valor. Esto **no** prueba que el comparador bitwise directo esté mal para `Attribute(value:)`, cuyo comportamiento nativo medido está en §§12–19; tampoco identifica qué decisión de invalidación posterior convierte cada escritura en una evaluación adicional. No hay dump byte a byte por escritura para estas tres trazas. La causa mecanística individual queda pendiente.

**Comandos/evidencia.** El control previo quedó registrado en §23: `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-parent-control/debug --configuration debug` y el equivalente `--configuration release`, seguido de `python3 tools/GraphContinuationProbe/compare.py` para `VALUES`, starts `53 136 237`, count `1`. En esta revisión se intentó reconstruir la evidencia en scratch nuevo con `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-audit-current-debug --configuration debug`; falló antes de lanzar los binarios porque no está instalado el módulo temporal `AttributeGraph` en `/private/tmp/sag-native-interfaces` (`no such module 'AttributeGraph'`, log `/private/tmp/ag-values-audit-current-debug/build-native-debug.log`). Por ello, las cifras de la tabla son la evidencia conservada en §23, no una reproducción nueva de este turno.

## 28. Inventario de políticas en llamadas de `makeInput` y `makeRule` de SwiftUICore

Método: `rg -n 'makeInput\\(|makeRule\\(' SwiftUICore/Sources --glob '*.swift'` encuentra **73 sitios de llamada**. `Graph.makeInput` y ambas sobrecargas de `Graph.makeRule` declaran `comparison: ValuePolicy = .viewValue` (`AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift:465,717,729`). Por eso, los sitios listados como predeterminados usan efectivamente `.viewValue`. Se inventarían las invocaciones literales; no se incluye `makeStatefulRule` ni `makeMap`.

### Sitios explícitos: 21

| Política suministrada | Llamadas exactas y papel |
|---|---|
| `.stateWrite` — 1 | `Views/State.swift:41`: señal `Attribute<Void>` de `@State`. **No compara el `Value` almacenado**; `StoredLocation.set` en `Views/StoredLocation.swift:49–61` encola la escritura y `applyWrite` en líneas 63–68 asigna siempre, incrementa `version` e invalida después la señal. |
| `.comparison(.equatableAlways)` — 1 | `Views/State.swift:44`: input `UInt64 versionAttr` de `@State`; compara la versión, no el valor genérico de `@State`. |
| `.comparison(.equatableUnlessPOD)` — 19 | `Views/AnyView.swift:41` (vista dinámica); `Views/TupleView.swift:68,192,203,206,219,222,226,242` (entradas de vistas hijas); `Layout/HStack.swift:75` (vista hija); `Views/View.swift:136` (resultado de `OptionalUnwrapRule`; el argumento explícito está en línea 138); `Host/GraphHost.swift:76–82` (Time, EnvironmentValues, Transaction, dos seeds, hidden-for-reuse y preference keys) y `Host/GraphHost.swift:423` (vista raíz). |

El raw `3` de `@State` confirmado en §26 pertenece a la comparación del valor escrito por el setter nativo; en las llamadas SwiftUICore de arriba, raw `3` aparece en `versionAttr` y en la señal se usa `.stateWrite`. El código local no declara una llamada de `makeInput`/`makeRule` que aplique `0x103` al valor genérico almacenado por `@State`.

### Sitios que heredan el default `.viewValue`: 52

Cada número es una línea con una llamada; todos usan el default de `Graph.swift:465` o `717/729`.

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

Los 52 defaults no son evidencia de que todos esos valores tengan la semántica nativa de `viewValue`: son la política que el motor les asigna por omisión. La etiqueta de papel se deduce del tipo/variable alrededor de la llamada en el archivo indicado.

### Contraste con las mediciones y discrepancias a revisar

- **`Attribute(value:)`:** §§12–19 y §22 miden la vía del constructor Apple y justifican `.bitwise` ahí. Ninguna de las 73 llamadas inventariadas es una invocación textual a `Attribute(value:)`; no se debe propagar automáticamente esa conclusión a todas las entradas de SwiftUICore.
- **Vistas y `viewValue`:** la matriz de `ESCENARIO-OBSERVABLE-STATE.md` (§§ inicial y R5) muestra para los casos probados que valores POD de vista siguen bytes incluso ante `==` adversario, mientras valores compuestos pueden involucrar igualdad de campos y tener una pasada fría adicional. Los sitios explícitos `.equatableUnlessPOD` y los 52 defaults `.viewValue` coinciden en varios controles medidos, pero la equivalencia universal no queda probada: `.equatableUnlessPOD` cae a bytes para un valor no-POD no-Equatable como conjunto, mientras `.viewValue` puede recorrer campos. Los agregados de vista no medidos quedan pendientes.
- **`@State`: discrepancia estática identificada.** El nativo compara el valor propuesto por el setter con `compareValues`, modo `EquatableAlways` más COW (`0x103`, §26), y las mediciones calientes de `ESCENARIO-OBSERVABLE-STATE.md` muestran supresión/actualización de acuerdo con `==` en los controles adversarios. En SwiftUICore, `.stateWrite` se aplica a la señal `Void` (`State.swift:41`), no a `Value`; `StoredLocation.applyWrite` siempre reemplaza el valor e incrementa la versión (`StoredLocation.swift:63–68`), cuyo atributo es `.equatableAlways` (`State.swift:44`). **Por inspección estática**, el setter local no tiene un guard de igualdad del nuevo valor antes de actualizar versión e invalidar. Es una discrepancia con los casos nativos calientes iguales y merece una prueba específica; no se ejecutó prueba en este bloque, así que no se declara aquí una reproducción dinámica del fallo.
- **Environment:** hay un input raíz `EnvironmentValues` con `.equatableUnlessPOD` (`GraphHost.swift:77`), reglas `ChildEnvironment` con default `.viewValue` (`View+Modifiers.swift:181`) y getters/transforms de environment fuera de estas 73 llamadas. No hay llamada directa con `ValuePolicy.environment` en este inventario. §§24–26 y `ESCENARIO-OBSERVABLE-STATE.md` muestran diferencias frío/caliente y no confirman una única política interna nativa para environment. **Resultado: no se puede declarar coincidencia ni discrepancia universal**; el root input y las reglas derivadas deben auditarse por separado.
- **Outputs internos restantes:** `DisplayList`, `LayoutComputer`, reglas de contenido, preferencias, `Time`, `Transaction`, seeds y flags de host no tienen una matriz nativa por tipo en §§12–26. Su default es una decisión actual del motor, no una política medida; quedan sin validar contra el oráculo.

**Comandos del inventario y referencias:** `rg -n 'makeInput\\(|makeRule\\(' SwiftUICore/Sources --glob '*.swift'` (73 sitios); `rg -n 'func make(Input|Rule)|comparison:.*=' AttributeGraph/Sources/SwiftAttributeGraph --glob '*.swift'` (defaults); lecturas de `Graph.swift:465,717,729`, `State.swift:20–51`, `StoredLocation.swift:49–68`, `ValueComparator.swift:36–65`, y `ComparisonPlan.swift:1–85`; mediciones en §24, §26 y `ESCENARIO-OBSERVABLE-STATE.md`. No se cambió código ni se ejecutaron pruebas.

## 29. Prueba de caracterización de escrituras de `@State` en SwiftUICore

Se añadió [StateWritePolicyTests.swift](../../SwiftUICore/Tests/SAGCoreTests/StateWritePolicyTests.swift), con un test que observa reevaluaciones de una regla dependiente tras una escritura igual y otra distinta de `@State`. Incluye `Int`, `Double` (`+0.0` → `-0.0`), `Array` de igual contenido y un tipo `Equatable` cuya igualdad considera iguales dos representaciones distintas. La expectativa codifica el comportamiento caliente medido: igualdad según `Equatable` no debe reevaluar; valor distinto sí.

**Resultado de la verificación:** se intentó ejecutar `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-state-red --filter StateWritePolicyTests` desde `SwiftUICore`, con caches aislados y salida en `/private/tmp/sagcore-state-red-build.log`. El paquete no llegó a compilar el test: los tipos `AnimatableValueRule`, `DisplayListItemRule` y `ViewBodyRule` no conforman al protocolo `StatefulRule`, que ahora requiere `mutating func updateValue()`. Por ello la aserción no llegó a fallar ni a pasar; el test está escrito, pero todavía **no se ha demostrado como prueba roja**. No se cambió código de producción ni se tocó `SwiftAttributeGraph` en esta tarea.

**Propuesta, sin implementar:** comparar el valor propuesto contra el valor almacenado en el camino de escritura de `StoredLocation` usando la misma política observada en `StoredLocationBase.set` (`compareValues`, opciones `0x103`, §26), antes de encolar/aplicar la escritura que aumenta la versión e invalida la señal. La comparación debe corresponder al valor genérico guardado; `.stateWrite` sobre `Attribute<Void>` es solo la señal y no basta. El gate debe suprimir la mutación únicamente cuando la comparación indique igualdad, preservando la escritura y la invalidación para valores distintos. No se modifica el comparador del motor dentro de esta tarea.

**Pruebas relacionadas:** el nuevo test cubre los cuatro tipos/casos y espera una reevaluación para el valor distinto. `SwiftUICore/Tests/SAGCoreTests/EnvironmentTests.swift` ya caracteriza cortes de igualdad de `EnvironmentValues`, y `ViewInputsOutputsTests.swift` caracteriza el corte de una vista igual; no son pruebas de escrituras de `@State` y no deberían cambiar por este ajuste. La compilación bloqueada impidió confirmar el test nuevo y la suite.

## 30. Repetición de semillas VALUES 53, 136 y 237 en Debug y Release

Se regeneró `/private/tmp/sag-native-interfaces/AttributeGraph` para reparar la ausencia del módulo que impedía compilar la sonda. Se usó `tools/NativeProbe/run.py` únicamente para preparar interfaces y el stub local del SDK; no se ejecutó el probe general. Después se construyó el fixture de `GraphContinuationProbe` para ambas configuraciones y se repitió tres veces cada semilla con `compare.py`, fase `VALUES`, 40 operaciones, un worker y un proceso por semilla. Los binarios propios se construyeron desde el checkout cuyo `HEAD` es `4d4a7e8`.

| Semilla | Debug, 3 repeticiones | Release, 3 repeticiones | Primera diferencia | Clasificación |
|---|---|---|---|---|
| 53 | Diferencia en las 3 | Diferencia en las 3 | op 21: nativo `val_rd:v1(out=0,ec=1)`, motor `val_rd:v1(out=0,ec=2)` | Solo contador de evaluaciones; valor igual. |
| 136 | Diferencia en las 3 | Sin diferencias en las 3 | op 22 en Debug: nativo `val_rd:v0(out=3,ec=1)`, motor `val_rd:v0(out=3,ec=2)` | Solo contador; Debug/Release difieren. |
| 237 | Diferencia en las 3 | Diferencia en las 3 | op 29: nativo `val_rd:v0(out=0,ec=1)`, motor `val_rd:v0(out=0,ec=2)` | Solo contador de evaluaciones; valor igual. |

**Causa y límites.** La variación de configuración queda confirmada para la semilla 136; por tanto, no se generaliza su divergencia de Debug a Release. El control padre/candidato documentado en §23 reporta que el padre `4d4a7e8^` coincide en estas semillas y el candidato presenta estas diferencias; el diff del commit cambia la comparación de `Attribute(value:)` de `.equatableAlways` a `.bitwise` (`Sources/SwiftAttributeGraph/Attribute/Attribute+AppleCreation.swift`). Esto apoya que el cambio de política es la causa a nivel de commit de las nuevas diferencias. Las trazas actuales solo prueban reevaluación adicional con salida de valor igual; no identifican por sí mismas la transición interna que elevó `ec`, ni demuestran una falla de la comparación byte a byte directa. Esa causa mecanística queda pendiente.

**Corrección acotada propuesta, no implementada:** no revertir globalmente `.bitwise`, porque eliminaría las 161 coincidencias VALUES registradas en §22. Primero aislar una secuencia roja mínima para cada clase que solo diverge en contador y confirmar, con salida del nativo y del motor, el punto donde el comparador decide actualizar. Después introducir una política/ramal más específico en el sitio de creación o escritura que reproduzca la política nativa medida allí, manteniendo `.bitwise` para los casos de `Attribute(value:)` que explican las 161 semillas recuperadas. No asignar una política por tipo sin medir la misma operación y tipo en el nativo.

**Comandos ejecutados y resultados:** preparación de interfaces mediante `prepare_interfaces(Path('/private/tmp/sag-native-interfaces'), sdk)` de `tools/NativeProbe/run.py` (completada tras habilitar acceso de red); `python3 tools/GraphContinuationProbe/build.py --scratch /private/tmp/ag-values-recheck-debug --configuration debug` y el equivalente `--configuration release` (ambos completados). Para cada repetición se invocó `compare.py` con los binarios `native-debug` y `own/arm64-apple-macosx/debug/Probe` (o los equivalentes de Release), `--phases VALUES --starts 53 136 237 --count 1 --ops 40 --workers 1`, y una ruta `--output` distinta (`repeat-1`, `repeat-2`, `repeat-3`). Logs, `summary.json` y trazas están bajo `/private/tmp/ag-values-recheck-debug/` y `/private/tmp/ag-values-recheck-release/`. No se editó producción ni se ejecutó la suite de AttributeGraph.

## 31. Diagnóstico de conformidad `StatefulRule` en SwiftUICore

### Compilación observada

Desde `SwiftUICore`, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift build --disable-sandbox --scratch-path /private/tmp/sagcore-diag-build` terminó con **exit 1**. Salida completa: `/private/tmp/sagcore-diag-build-final.log`. El compilador indica que `AnimatableValueRule`, `DisplayListItemRule<V,S,T>` y `ViewBodyRule<V>` no conforman a `StatefulRule`, y señala que el protocolo requiere `mutating func updateValue()` sin argumentos (`AttributeGraph/Sources/SwiftAttributeGraph/Rule/StatefulRule.swift:16`).

La prueba filtrada `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-diag-test --filter StateWritePolicyTests` terminó con **exit 1**; salida completa: `/private/tmp/sagcore-diag-test.log`. Se detuvo por las mismas no conformidades durante la emisión del módulo SAGCore; no ejecutó `StateWritePolicyTests`, así que todavía no establece un resultado rojo o verde para las aserciones de `@State`.

### Diagnóstico por regla

| Regla | Implementación actual | Origen según `git blame`/`git log` | Diagnóstico y ajuste mínimo propuesto |
|---|---|---|---|
| `AnimatableValueRule` | `public mutating func updateValue(_ context: inout RuleContext<Double>)` (`SwiftUICore/Sources/SAGCore/Animation/AnimatableValueRule.swift:46`) | Commit `76c636b`, 2026-11-20, `Add C9 step 1: animatable value jumps without animation`. | Firma antigua. Cambiar a `public mutating func updateValue()` y reemplazar los accesos a `context.value`/`context.hasValue` por las propiedades `value`/`hasValue` del protocolo dentro del contexto activo. |
| `DisplayListItemRule` | `public mutating func updateValue(_ context: inout RuleContext<DisplayListItem>)` (`SwiftUICore/Sources/SAGCore/DisplayList/DisplayListItemRule.swift:70`) | Commit `5e5986a`, 2026-11-20, `Add C8 display list item rule with content exclusion cut`. | Firma antigua. Cambiar a `public mutating func updateValue()` y usar la propiedad activa `context` de `StatefulRule` para `anyInputsChanged`, conservando las demás lecturas/escrituras. |
| `ViewBodyRule` | `mutating func updateValue(_ context: inout RuleContext<V.Body>)` (`SwiftUICore/Sources/SAGCore/Views/View.swift:66`) | Commit `a115f96`, 2026-11-24, `fix(view): bind dynamic properties to GraphHost and pass host in GraphInputs`. | Firma antigua. Cambiar a `mutating func updateValue()` y escribir el resultado con la propiedad `value` de `StatefulRule`; mantener la inicialización de `DynamicPropertyCache`. |

### Clasificación y origen del desfase

No es un simple renombre: cada tipo sí tiene un método homónimo, pero **su firma no satisface el requisito actual**, por lo que falta el testigo exacto `updateValue()`. En M3, commit `aae466c` del 2026-11-14, el protocolo originalmente exigía `mutating func updateValue(_ context: inout RuleContext<Value>)`. El commit `b98f4c1` del 2026-11-27 cambió la API al formato sin argumentos y añadió contexto activo (`ThreadLocalGraph`), indicando en su descripción que las reglas de prueba existentes se migraban al nuevo formato. Las tres implementaciones de SwiftUICore conservaron la firma previa; el cambio de API entre dos repositorios dejó desactualizadas esas conformidades.

**Alcance de este registro:** diagnóstico y propuesta únicamente. No se aplicaron los tres cambios ni se modificó `SwiftAttributeGraph`. La prueba `StateWritePolicyTests` sigue sin ejecutarse; el siguiente paso requiere autorización para actualizar las reglas core y volver a correr el filtro.

## 32. Migración de reglas core a la firma actual de `StatefulRule` y prueba de `@State`

### Cambios en SwiftUICore

Se actualizaron solo las tres reglas cuya firma no conformaba con `StatefulRule.updateValue()`:

- `Sources/SAGCore/Animation/AnimatableValueRule.swift`: `updateValue(_ context: inout RuleContext<Double>)` ahora es `updateValue()`; el cuerpo usa `hasValue`, `value` y `value = output` del contexto activo.
- `Sources/SAGCore/DisplayList/DisplayListItemRule.swift`: `updateValue(_ context: inout RuleContext<DisplayListItem>)` ahora es `updateValue()`; conserva `context.anyInputsChanged(...)` mediante la propiedad activa del protocolo y escribe con `value = ...`.
- `Sources/SAGCore/Views/View.swift`: `ViewBodyRule.updateValue(_ context: inout RuleContext<V.Body>)` ahora es `updateValue()` y escribe con `value = v.body`.

No se cambió el comportamiento intencional de los cuerpos, la política de `@State` ni las llamadas de `makeInput`/`makeRule`. `SwiftAttributeGraph` no se modificó. `git diff --check` terminó sin salida, y el diff de producción contiene solo estas sustituciones de firma y acceso al contexto.

### Compilación y prueba dirigida

Desde `SwiftUICore`, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift build --disable-sandbox --scratch-path /private/tmp/sagcore-block32-build` terminó con **exit 0**. La salida completa, incluidas advertencias de caché SwiftPM/deprecaciones existentes, está en `/private/tmp/sagcore-block32-build.log`. No hubo errores de API adicionales.

`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-test --filter StateWritePolicyTests` compiló y ejecutó el test, pero terminó con **exit 1** y 8 incidencias: en los cuatro casos, después de escribir el valor igual el contador fue `2` en vez de `1` (`StateWritePolicyTests.swift:56`), y después del valor distinto fue `3` en vez de `2` (línea 63). La salida completa está en `/private/tmp/sagcore-block32-test.log`.

**Interpretación:** para `Int`, `Double` `+0.0 → -0.0`, `Array` de igual contenido y el tipo con `Equatable` personalizado, la escritura igual sí ejecutó la regla dependiente. La escritura distinta también produjo una ejecución adicional. Por tanto, el hallazgo de que el setter local no suprime escrituras iguales queda demostrado por esta prueba; la prueba no indica que el valor final sea incorrecto.

### Suite existente

Se ejecutó `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-all` (**exit 1**, salida completa `/private/tmp/sagcore-block32-all.log`). El resumen de Swift Testing informó **471 tests en 124 suites y 11 incidencias**. Fallaron tres funciones de test: la nueva `equalStateWritesDoNotReevaluateAndDifferentWritesDo` (8 incidencias) y dos preexistentes:

- `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation`: conteos esperados `nodeCount=9` y `liveSubgraphCount=3`; observados `12` y `6` (`DynamicContainerTests.swift:305–306`).
- `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`: el orden observado pone `updateCallback` antes de `ruleRun`, distinto del orden esperado (`GraphHostTests.swift:373`).

Ambas pruebas preexistentes se repitieron aisladas y volvieron a fallar; logs: `/private/tmp/sagcore-block32-dynamic-filter.log` y `/private/tmp/sagcore-block32-graphhost-filter.log`. No se ejecutó una comparación de la suite contra el código previo a esta migración, así que no se atribuyen causalmente al cambio de firma. El resto no reportó incidencias en la corrida completa.

**Comandos:** compilación y filtro arriba; suite completa; además los filtros `--filter step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` y `--filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`, con el mismo scratch de la suite y salida aislada en los logs indicados. No se modificaron otras reglas o APIs.

## 33. Línea base de los fallos de DynamicContainer y GraphHost

### Corridas aisladas en el árbol actual

Se ejecutó cada test tres veces en `SwiftUICore`, con `--skip-build` después de la primera compilación, usando `--filter` por nombre exacto. Las seis corridas fueron estables:

| Test | Corridas actuales | Resultado en cada corrida |
|---|---|---|
| `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` | `/private/tmp/sagcore-dynamic-r1.log` a `r3.log` | Las 3 fallan en `DynamicContainerTests.swift:305–306`: `nodeCount=12` frente a `9`; `liveSubgraphCount=6` frente a `3`. |
| `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead` | `/private/tmp/sagcore-graphhost-r1.log` a `r3.log` | Las 3 fallan en `GraphHostTests.swift:373`: se observa `updateCallback` antes de `ruleRun`, pero el test espera `ruleRun` antes de `updateCallback`. |

Comando representativo: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --skip-build --scratch-path /private/tmp/sagcore-block32-all --filter <nombre-exacto>`. Cada corrida tiene su log separado; la suite completa está en `/private/tmp/sagcore-block32-all.log`.

### Línea base previa al cambio de firma del protocolo

`SwiftUICore` sí es un repositorio Git: `git -C SwiftUICore rev-parse --show-toplevel` devuelve `.../SwiftUICore`, `HEAD=e837d01`, y `git show HEAD:<archivo>` confirma que las tres reglas conservan la firma antigua con parámetro. Se prepararon worktrees temporales limpios de `SwiftUICore@e837d01` y `AttributeGraph@f66c595` (`b98f4c1^`), junto con el `CoreGraphics` local enlazado en la ruta relativa requerida. El primer filtro compiló los targets y ejecutó cada test; las dos pruebas se repitieron tres veces con el binario construido:

| Test | Corridas de línea base | Clasificación |
|---|---|---|
| `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` | 3/3 fallan exactamente igual en las líneas 305–306 (`12` vs `9`; `6` vs `3`). Logs `/private/tmp/sagcore-baseline-dynamic-r1.log` a `r3.log`. | **Ya fallaba en la línea base**; no es una regresión introducida por el cambio de firma ni por los commits posteriores del motor. |
| `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead` | 3/3 pasan. Logs `/private/tmp/sagcore-baseline-graphhost-r1.log` a `r3.log`. | **No fallaba en la línea base.** El fallo actual aparece en el motor posterior. |

La primera corrida de línea base compiló contra `AttributeGraph@f66c595` y `SwiftUICore@e837d01`; las repeticiones usaron `--skip-build`. Los worktrees se crearon con `git -C AttributeGraph worktree add --detach ... f66c595` y `git -C SwiftUICore worktree add --detach ... e837d01`. Desde el worktree de core se ejecutó `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-baseline-scratch --filter <nombre-exacto>`; las salidas están bajo `/private/tmp/sagcore-baseline-*.log`.

### Bisect acotado del fallo de GraphHost

Para comparar el motor desde `b98f4c1` hasta `4d4a7e8`, se usó otra copia temporal del core en `e837d01` con solo la adaptación de las tres firmas ya presentes en el árbol de trabajo actual; no se tocó el árbol de trabajo real. Se probaron commits de la cadena de primer padre, con scratch nuevo por commit para evitar reutilizar objetos de otra revisión. Comando de cada punto: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path <scratch-del-commit> --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`. Resultados observados: `b98f4c1` pasa; `d37c34f` pasa; `de6db48` pasa; `0992676` pasa; `0c7b23d` falla; `8755b54` falla; el `4d4a7e8` del árbol actual falla. Los logs del bisect están en `/private/tmp/ag-graphhost-bisect/test-*.log`.

**Primer commit que introduce el fallo observado en la cadena de primer padre:** `0c7b23d` (`fix(shared): align context counters and update requests with native behavior`), 28 nov. Su padre directo `0992676` pasa el test y `0c7b23d` falla. La prueba deja de coincidir en el orden de callback de actualización y evaluación de la regla. El diff se revisó con `git -C AttributeGraph show 0c7b23d -- Sources/SwiftAttributeGraph/Graph/Graph.swift Sources/SwiftAttributeGraph/Subgraph/Graph+NodeCache.swift`; agrega el drenaje de callbacks pendientes al comienzo de `Graph.update` y enruta `setNeedsUpdate`/callbacks al contexto activo.

**Causa probable (inferida):** en `Sources/SwiftAttributeGraph/Graph/Graph.swift`, el commit agrega al inicio de `Graph.update` el drenaje `if isValid(subgraph), hasAnyPendingUpdateCallback { flushUpdateCallbackIfReady() }`. El mensaje del commit especifica que los callbacks pendientes se drenan antes de que `Subgraph.update` seleccione atributos. Esto concuerda directamente con el nuevo orden observado (`updateCallback` antes de `ruleRun`) frente al orden que exige la prueba. La corrida demuestra correlación temporal con `0c7b23d` y el diff ofrece un mecanismo consistente; no demuestra por sí sola que esa línea sea el único factor causal.

**Causa probable de `DynamicContainer` (inferida):** el fallo es reproducible con el motor `b98f4c1^`; la prueba espera que la retirada inmediata solicitada durante una evaluación devuelva al instante tres atributos y tres subgrafos al conteo base, pero el motor mantiene ese exceso en las tres corridas. Es un problema preexistente de limpieza/conteo de subgrafos dinámicos en el escenario de invalidación durante la regla, no causado por la migración de firmas ni por commits posteriores a `b98f4c1`. No se aisló más el mecanismo interno.

Los worktrees temporales se retiraron al terminar. No se hizo benchmark ni se modificó código de producción o pruebas en los repositorios actuales. La única adición permanente de esta auditoría es esta sección.

## 34. Orden nativo del callback durante el bracket de render de GraphHost

### Procedencia de la expectativa del test

`git log -S'renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead' -- Tests/SAGCoreTests/GraphHostTests.swift` localiza su incorporación en `44f23d3` (2026-11-20), commit **“Implement C2a full host update transaction cycle and continuation retry”**. `git blame -L 360,381 -- Tests/SAGCoreTests/GraphHostTests.swift` atribuye a ese commit el comentario del bracket y las líneas esperadas `ruleRun` antes de `updateCallback` (`GraphHostTests.swift:360-381`). El comentario cita `FASE2 §3.1-3.2`, cuyo diagrama enumera `ViewGraph.updateOutputs` antes de `AGGraphGetWeakValue`; no presenta una medición que compare directamente el callback con la ejecución de una regla. El propio test dice que el callback se drena en la lectura débil (`GraphHostTests.swift:371-378`).

La expectativa, por tanto, se escribió como parte del modelo del test en `44f23d3`, apoyándose en el bracket de render documentado, pero **no cita evidencia nativa para el orden relativo `ruleRun`/`updateCallback`**. Además, el test previo `updateCycleWithExplicitSetNeedsUpdateDeferredCallbackTransactionAndRootRuleRead` ya esperaba `updateCallback` antes de `ruleRun` para una lectura raíz directa (`GraphHostTests.swift:134-140`); son caminos distintos y el test del bracket no explica la diferencia con una medición.

### Orden visible en el binario nativo

El volcado disponible de SwiftUICore es `NativeAttributeGraphBackendProbe/core/SwiftUICore_full_disass.txt`, imagen UUID `6890D0C7-F5AE-3146-AB4C-9C73CC20DC72`; su cabecera en `SWIFTUICORE_FASE2_CICLO_GRAPHHOST.md:1` la identifica como macOS 15.8 y cache UUID `32E86D52-632D-3AF0-A485-E33C040789A0`. En esta auditoría `sw_vers` informó macOS 15.8.3, build `24H241`, pero **no pude demostrar que ese volcado de SwiftUICore corresponda exactamente al parche 15.8.3**. `dwarfdump --uuid tools/scratch/extracted_binaries/SwiftUICore` confirmó el UUID de la imagen. La extracción directa no se pudo repetir: el framework no existe como archivo en `/System/Library/Frameworks/SwiftUICore.framework`, `dyld_shared_cache_util` no está disponible mediante `xcrun`, y `dyld_info -disassemble` sobre la imagen extraída advierte `__DATA_CONST segment missing SG_READ_ONLY flag` y no produce un desensamblado utilizable. Se usó el volcado guardado y se verificó su UUID, sin atribuirle silenciosamente la versión de parche.

En ese volcado, `ViewRendererHost.render(interval:updateDisplayList:targetTimestamp:)` comienza en `0x1e7a2fc58`; el cierre #2 comienza en `0x1e7a32b90` (`nm -nm tools/scratch/extracted_binaries/SwiftUICore` y `f2_calls.txt`). El desensamblado del cierre muestra esta secuencia:

1. `0x1e7a32c54`: `Update.dispatchActions()`.
2. `0x1e7a32c64`: `ViewGraph.beginNextUpdate(at:)`.
3. `0x1e7a32c6c`: `ViewGraph.updateOutputs(async: false)`.
4. `0x1e7a32c70`: `Update.dispatchActions()` y, más tarde, `0x1e7a32d70`: `AGGraphGetWeakValue`.

Dentro de `ViewGraph.updateOutputs(async:)` (`0x1e7a3cf18`), el orden de llamadas es `GraphHost.instantiateIfNeeded()` (`0x1e7a3cfbc`) y luego `AGSubgraphUpdate` (`0x1e7a3d0a0`), según `SWIFTUICORE_FASE2_CICLO_GRAPHHOST.md:3.1-3.2` y `f2_calls.txt`. SwiftUICore no llama explícitamente al callback en ese código: éste se registró desde `GraphHost.init(data:)` (`0x1e7679988`, `FASE2 §1.3`).

La posición relativa del callback y las reglas se confirma en el AttributeGraph nativo de macOS 15.8.3: `AttributeGraph-15.8.3-decompiled/misc/1b1a5cc84_AG_Subgraph_update.c`, función `AG::Subgraph::update` (`0x1b1a5cc84`), llama a `Graph::call_update` bajo la condición de callback pendiente antes de comprobar estado/flags y antes de inicializar el recorrido de subgrafos y nodos (C, primeras líneas ejecutables después de cargar `Graph*`; `sed -n '45,80p'` sobre el archivo). La imagen de AttributeGraph 15.8.3 está identificada en `CONTINUACION-GPT-BLOQUE1.md:14-25` por UUID `B8871E2F-044F-31C5-944E-9655E0979E9A`. En conjunto, la ruta nativa instancia las salidas, entra en `AGSubgraphUpdate`, entrega el callback pendiente y luego evalúa las reglas. La conclusión del orden es directa para AttributeGraph 15.8.3; el enlace a la llamada de SwiftUICore se basa en el volcado indicado, cuya versión de parche exacta queda sin confirmar.

### Motor actual: tres repeticiones

Se ejecutó tres veces el filtro exacto desde `SwiftUICore`, reutilizando el binario ya compilado en el scratch de la auditoría anterior:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --skip-build --scratch-path /private/tmp/sagcore-block32-all --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead
```

Las tres terminaron con exit 1, de manera idéntica. Logs completos: `/private/tmp/sagcore-order-current-r1.log`, `r2.log` y `r3.log`. En cada corrida la línea 373 compara una expectativa con `ruleRun` antes de `updateCallback` contra el log observado `instantiateOutputs`, `updateCallback`, `ruleRun`, `readWeak`. No hubo variación entre repeticiones.

El cambio que explica el orden actual está en `AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift:382-384`: `Graph.update` llama a `flushUpdateCallbackIfReady()` al inicio, antes de entrar al recorrido de candidatos de las líneas 401-408. `git show 0c7b23d` confirma que se añadió en `0c7b23d`, el primer commit en el bisect anterior que hizo fallar este test; su padre `0992676` lo pasaba (`HALLAZGOS-VALUES.md:515-521`). El registro previo del bloque también informa que el drenaje nativo ocurre antes de seleccionar atributos (`CONTINUACION-GPT-BLOQUE1.md:33-42`).

### Conclusión

**Conclusión (a), con el límite de versión señalado arriba:** la expectativa del test está desactualizada para el comportamiento nativo observado. El motor actual entrega el callback antes de evaluar reglas, que es el orden del `AG::Subgraph::update` nativo de macOS 15.8.3. No se afirma que el test sea innecesario para siempre: debe conservarse como prueba del bracket solo si su expectativa se actualiza o si una medición de SwiftUI real demuestra un orden distinto. Para cerrar específicamente la incertidumbre de versión faltaría extraer y verificar el UUID de SwiftUICore desde el shared cache de macOS 15.8.3; para reabrir la conclusión funcional haría falta una traza nativa de render que registre, en el mismo pase, callback y ejecución de regla.

**Árbol de trabajo:** esta sección es la única edición de documentación de esta auditoría. No se modificaron código, pruebas ni commits.

## 35. Expectativa del bracket de GraphHost y propuesta de comparación para @State

### Tarea 1: expectativa actualizada

En `SwiftUICore/Tests/SAGCoreTests/GraphHostTests.swift`, test `renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead`, se cambió solo la expectativa del log para poner `updateCallback` antes de `ruleRun`. El mensaje de la aserción ahora refleja que el callback se entrega antes de correr las reglas de salida, y un comentario cita `AG::Subgraph::update` y esta sección 34. No se cambió producción.

Comando ejecutado desde `SwiftUICore`:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-all --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --skip-build --scratch-path /private/tmp/sagcore-block32-all --filter renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead
```

La primera corrida compiló y pasó; las dos repeticiones con `--skip-build` también pasaron: **3/3**, un test en una suite por corrida, cero fallos. Salidas completas: `/private/tmp/sagcore-order-fixed-r1.log`, `r2.log` y `r3.log`.

### Tarea 2: comparación aplicada y pruebas

La escritura que asigna el valor, incrementa la versión e invalida la señal está en `SwiftUICore/Sources/SAGCore/Views/StoredLocation.swift`. `applyWrite` ahora compara `_value` y el nuevo valor con `ComparisonOptions(mode: .equatableAlways).union(.copyOnWrite)` (raw `0x103`). Si son iguales, retorna `false` sin escribir ni incrementar versión; `StoredLocationWrite.apply` entonces no invalida la señal. Si son distintos, conserva la asignación, el incremento de versión y la invalidación.

Inventario de llamadores: `rg -n '\\bapplyWrite\\(' SwiftUICore --glob '*.swift'` encontró una declaración y un único llamador, `StoredLocationWrite.apply`; ambos están actualizados. No aparecen otros llamadores en fuentes ni pruebas.

La prueba `StateWritePolicyTests.equalStateWritesDoNotReevaluateAndDifferentWritesDo` pasó. Abarca `Int`, `Double` `0.0 → -0.0`, `[Int]` con el mismo contenido y un tipo cuyo `==` propio considera iguales los valores 1 y 2; en los cuatro casos la escritura igual mantuvo una evaluación, y el control de valor distinto produjo la segunda evaluación. Salida completa: `/private/tmp/sagcore-state-policy-after.log`.

La suite completa, con `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-block32-all`, ejecutó 471 pruebas en 124 suites y terminó con 2 incidencias, ambas en la ya conocida `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation`: `nodeCount` fue 12 frente a 9 y `liveSubgraphCount` 6 frente a 3 (`/private/tmp/sagcore-all-after-state.log`). `StateWritePolicyTests` pasó y `GraphHostTests.renderTransactionBracketSeparatesUpdateOutputsFromWeakRootOutputRead` pasó. Frente a la corrida anterior (471 pruebas, 11 incidencias: 8 de la prueba nueva de State, 2 de DynamicContainer y 1 de GraphHost), quedan las mismas 2 incidencias de DynamicContainer: bajaron 9; no apareció un fallo nuevo.

### Pasada fría pendiente de paridad

La matriz nativa de `ESCENARIO-OBSERVABLE-STATE.md` registra para `[Int]` reconstruido con el mismo contenido `@State`: `ejecuta / salta / salta` en tres repeticiones; también documenta una pasada fría adicional para algunas representaciones iguales de arrays y Strings. La prueba actual del motor confirma que una escritura igual de `[1, 2]` no reevalúa desde su primera escritura. Por tanto, el comportamiento frío nativo de esos casos no queda reproducido por el cambio aplicado; la política se ajustó a los cuatro casos solicitados, pero esa diferencia queda abierta y debe medirse en un test dedicado antes de declarar paridad para colecciones.

No se modificó `SwiftAttributeGraph`, no se arreglaron las dos incidencias de DynamicContainer y no se hizo commit.

## 36. Auditoría sitio por sitio de las 73 llamadas de comparación en SwiftUICore

### Método y criterio

Se volvió a contar `rg -n 'make(Input|Rule)\\(' SwiftUICore/Sources --glob '*.swift'`: **73 invocaciones**. Política efectiva: los argumentos omitidos usan `.viewValue` (`AttributeGraph/Sources/SwiftAttributeGraph/Graph/Graph.swift:465,717,729`); `.equatableUnlessPOD` usa el plan de vista para POD, `==` para no-POD Equatable y bytes como fallback (`AttributeGraph/Sources/SwiftAttributeGraph/Comparison/ValueComparator.swift:38-46`); `.viewValue` recorre el plan de vista (`ValueComparator.swift:48-49`). La columna “sitio nativo” identifica el equivalente funcional, no afirma que una función privada de Apple corresponda 1:1 a cada invocación.

Clasificación conservadora:
- **Coincide (11):** invocaciones que producen valores de vista/contenido y usan `.viewValue`; solo coincide la política del sitio con los casos representativos medidos, no se generaliza a todos los tipos concretos.
- **No coincide (15):** hay un caso medido que contradice la política al menos para el tipo/ciclo indicado. En las filas genéricas de vista es una incompatibilidad condicional del modo para los composites Equatable medidos, no una afirmación de que toda ejecución de ese wrapper diverja.
- **Sin medir (47):** no hay una sonda del sitio/tipo concreto; se propone escenario en la última columna.

Las referencias de medición son `ESCENARIO-OBSERVABLE-STATE.md`, tabla inicial y ampliación R5; para `@State`, también §§26, 29 y 35 de este documento. **Inferido:** el efecto en body/reglas cuando una fila potencialmente discordante se usa con un tipo no probado.

### Inventario de las 73 llamadas

Abreviaturas de clasificación: **C** = coincide en los casos representativos medidos; **N** = no coincide para el caso medido señalado; **M** = sin medir. Sonda propuesta por fila: **V** (vista/composite), **E** (environment), **S** (State frío), **D** (DisplayList), **L** (layout), **P** (preferences), **H** (host internals).

| # | Archivo:línea | Qué crea | Política actual | Sitio nativo | Resultado / evidencia o escenario |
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

### No coincidencias prioritarias y efecto observable

Hay **15** filas no coincidentes según el criterio acotado arriba; se enumeran las diez prioritarias y se agrupan las equivalentes restantes:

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

### Escenarios mínimos para las 47 filas sin medir y para confirmar las diferencias

Formato común, siguiendo `ESCENARIO-OBSERVABLE-STATE.md`: vista mínima aislada, contador de `body`/evaluaciones, tres reemplazos en el mismo proceso (frío/caliente/caliente), control con cambio real, misma transacción y salida `evals=`; ejecutar el mismo fixture en SwiftUI 15.8.3 y en el host core, sin mezclar otros estados ni animaciones.

- **V — valores de vista y wrappers:** para cada familia de filas 4, 7, 12–18, 28, 43 y 53, usar una vista simple que almacene `Double` (`+0 → -0`), `Array` reconstruido igual, String largo con otro buffer y `Equatable` composite del R5; contar body al cruzar ForEach/condicional/AnyView/tupla/Optional/HStack/raíz. Esto confirma o descarta las 12 no coincidencias genéricas y cubre las filas 1–3 y 34,44,46,50,51,56,67,72.
- **S — pasada fría de State:** repetir exactamente `[Int]` reconstruido, String largo y los cuatro casos de `StateWritePolicyTests`; separar primer reemplazo de dos calientes y comparar conteos nativos/core. Cubre fila 5 y refina §35.
- **E — environment raíz y derivado:** cambiar un EnvironmentKey que contenga `Double`, Array y String iguales; leerlo desde una vista hija con y sin modifier que derive `ChildEnvironment`; registrar body del padre/hijo y actualizaciones frías/calientes. Cubre filas 27 y 37.
- **D — outputs de display list:** con una vista mínima de texto, color, imagen, forma, path y modifier visual, variar una propiedad equivalente y una distinta; contar regeneración del output y ejecución del consumidor. Cubre filas 8,10,19–21,23,26,30,32,49,55,60,62,64,66.
- **L — outputs de layout:** para `LayoutComputer` de cada familia de contenedores/figuras, repetir propuesta idéntica y una que cambie tamaño; contar resolución y generación de display list. Cubre filas 9,11,22,24,25,29,31,35,45,47,48,52,54,57–59,61,63,65,68–71,73.
- **P — preferencias:** cambiar `PreferenceKeys` y valores combinados, primero igual y luego distinto; contar combinación, propagación y body consumidor. Cubre filas 33 y 42.
- **H — valores internos del host:** mantener una vista fija y escribir `Time`, `Transaction`, `VersionSeed` (ambas), y `isHiddenForReuse` igual/distinto; contar actualización raíz y reglas dependientes. Cubre filas 6,36,38–41.

El recuento de filas del inventario da **11 coincide, 15 no coincide y 47 sin medir**. Los escenarios son propuestas; no se ejecutaron sondas, pruebas ni cambios de política en este bloque.

## 37. Mediciones observables de wrappers y host/environment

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

### Lectura frente al inventario de §36

- **Refina, no confirma universalmente, las filas `TupleView.swift:68, 192, 203, 206, 219, 222, 226, 242`:** el `TupleView` de dos elementos coincidió con el control directo en los tres payloads. Se reduce la prioridad de estas filas para esos casos; otras aridades/caminos siguen sin medir.
- **Sostiene una discrepancia observable candidata para `AnyView.swift:41`:** para Array y `MixedEq` el hijo no ejecutó body en la primera actualización dentro de `AnyView`, mientras que el control directo y `TupleView` sí lo ejecutaron. Para cero de signo los tres ejecutaron siempre. No se comparó aquí el motor local; el efecto divergente está observado en SwiftUI nativo entre esas construcciones y requiere repetir el fixture en el core para clasificar su paridad.
- **`ViewModifier` / `overlay` / `background` / `padding`:** los conteos del hijo siguieron el control en las muestras. No basta para cerrar las filas particulares del inventario: el contador del modificador personalizado no se activó y en padding cambiaron dos entradas a la vez.
- **`GraphHost.rootView`:** se observó 1/0/0 en los tres payloads. Como reemplazar la raíz incluye trabajo de host/reconstrucción, esta medición no identifica cuál política de comparación produce el conteo; fila 43 queda sin conclusión de política.
- **Environment (`GraphHost`):** en proceso aislado se observó 1/0/0 en los tres tipos; al ejecutar antes el sitio `viewValue`, el primer environment de Array pasó a 0/0/0. Es evidencia directa de sensibilidad a orden/calientamiento del proceso, consistente con el orden del arnés anterior (`viewValue` antes de `environment`), pero no identifica la comparación interna ni permite asignar una discrepancia fija a las filas 27/37.

### Siguiente medición

Prioridad 1: duplicar el mismo fixture en el host local para `AnyView` con Array y `MixedEq`, conservando exactamente el orden frío/caliente y el mismo proceso; registrar conteos del padre y del hijo por separado. Prioridad 2: aislar el setter de raíz de `GraphHost` y el input de environment con instrumentación de cada lado (escritura igual/distinta, primer acceso frío y dos calientes, procesos frescos y calentados). Para cerrar tuplas/modificadores, repetir con aridades de tupla representativas y contadores propios del modificador/layout, cambiando un solo campo cada vez. Estos escenarios son propuestas; no se ejecutaron comparaciones core en este bloque.

Los logs completos por caso permanecen en `/private/tmp/ag-priority-compare/{direct,tuple,anyview,modifier,overlay,background,padding,root,environment}*.log`; `environment-after-direct*.log` registra el control de orden. No se tocaron archivos de producción, no se ejecutaron suites y no se hizo commit.

## 38. Reejecución completa del fuzzer sobre 4d4a7e8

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

## 39. Modelo inicial de la pasada fría en escrituras de `@State`

La sonda nativa `/private/tmp/ag-state-repeat` se ejecutó seis veces: tres procesos con `array` y tres con `string`. Comando: `/private/tmp/ag-state-repeat array` y `/private/tmp/ag-state-repeat string`. En macOS 15.8.3 (24H241), arm64, las seis salidas fueron `body deltas: [1, 0, 0]`: la primera escritura igual de Array/String reconstruido ejecuta una pasada adicional; las dos siguientes no. La sección 26 documenta que el setter de `StoredLocationBase` llama a `compareValues` con opciones `0x103` y que el bit `fetchLayoutsSynchronously` (`0x200`) está ausente.

En el binario de AttributeGraph 15.8.3, el desensamblado de `LayoutDescriptor::fetch` (`0x1b1a62c20`) consulta el flag de fetch síncrono y, cuando no hay descriptor listo ni se solicita sincronía, toma la ruta de preparación asíncrona y devuelve sin descriptor; `LayoutDescriptor::compare` (`0x1b1a60dfc`) envía el caso de descriptor nulo a `compare_bytes_top_level` (`0x1b1a60f28`). Comando de lectura: `xcrun llvm-objdump --macho --disassemble --symbolize-operands --no-show-raw-insn tools/parity-AttributeGraph/macos-15.8.3-binario/AttributeGraph`, filtrado por `LayoutDescriptor::fetch` y `LayoutDescriptor::compare`. Esto respalda el fallback por bytes. Vincular esa ruta al primer write observado es una inferencia sustentada por la llamada de `StoredLocationBase.set` a `compareValues` con `0x103`, no una captura dinámica del descriptor en ese instante.

Se añadió primero `CompareValuesTests.stateComparisonFallsBackToBytesUntilLayoutIsReady`. Antes de la implementación, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-red --filter CompareValuesTests/stateComparisonFallsBackToBytesUntilLayoutIsReady` falló en la primera aserción: la comparación del motor devolvió `true` donde la prueba esperaba el fallback frío por bytes. El cambio introduce `ComparisonLayoutCache` y limita el fallback a comparaciones no-POD de modo 3 con `copyOnWrite`; la primera consulta sin bit síncrono compara bytes y registra el tipo como listo para consultas posteriores. Con `fetchLayoutsSynchronously` (`0x200`) la primera consulta usa directamente `==`. Las rutas `.bitwise` y `Attribute(value:)` no se modificaron.

Verificación tras el cambio:

- AttributeGraph: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-green --filter CompareValuesTests` — **8 pruebas pasan**.
- AttributeGraph Release: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-release --filter CompareValuesTests` — **8 pruebas pasan**.
- AttributeGraph completa: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/ag-cold-layout-full` — **897 pruebas en 146 suites pasan**.
- SwiftUICore: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --scratch-path /private/tmp/sagcore-cold-layout-full` — **471 pruebas en 124 suites; quedan 2 incidencias conocidas** en `DynamicContainerTests.step3DeferredRemovalReinsertionFinishRemovalDestroyParentObserverAndRuleEvaluation` (`nodeCount` 12 vs 9 y `liveSubgraphCount` 6 vs 3). `StateWritePolicyTests` pasó; tolera que Array/String lleguen fríos o ya precalentados.
- SwiftUICore Release: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release --disable-sandbox --scratch-path /private/tmp/sagcore-state-cold-release --filter StateWritePolicyTests` — **1 prueba pasa**. La misma prueba también pasa en Debug con `/private/tmp/sagcore-state-cold-hot-v2`.

**Alcance y límite:** este código no construye descriptors en segundo plano; modela de forma determinista la observación fría/caliente usando un miss por tipo y posteriores hits. El test de core permite que Array/String ya estén calientes al empezar, porque el orden de las pruebas puede precalentar un tipo global. No integra todavía el calentamiento compartido desde todas las políticas (`viewValue`, environment y otros comparadores), ni demuestra que todos los tipos no-POD tengan el mismo patrón. Por tanto, esto es un modelo inicial de la ruta `@State` `0x103`, no una reproducción completa del caché nativo. La combinación de `@State` con calentamiento previo desde otro sitio sigue pendiente de una prueba y de integrar el estado de readiness en los demás caminos si la evidencia lo exige.

## 40. Precalentamiento cruzado entre `viewValue`, environment y `@State`

Se amplió únicamente la copia temporal del arnés en `/private/tmp/ag-priority-compare/Sources/Compare/main.swift` con ejecuciones de tres hosts en este orden: control `@State`, vista directa (`viewValue`) y después `@State`, y environment y después `@State`. Se usó `[Int]` reconstruido igual; cada fila se ejecutó en un proceso nuevo para separar las cachés.

**AttributeGraph de Apple, macOS 15.8.3 (24H241), arm64:**

| Orden | Conteo de `body` tras las escrituras iguales |
|---|---|
| `@State` aislado | `1/0/0` |
| vista directa → `@State` | vista `1/0/0`; `@State` `1/0/0` |
| environment → `@State` | environment `1/0/0`; `@State` `0/0/0` |

Comandos: `/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare state array`, `/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare state-after-direct array` y `/private/tmp/ag-priority-compare/scratch/arm64-apple-macosx/release/Compare state-after-environment array`. Logs: `/private/tmp/ag-priority-compare/state-cross-{state,direct,environment}-array.log`. La observación muestra que la vista directa no precalienta el camino medido de `@State`, mientras que environment sí lo hace para este payload.

**Motor actual:** una sonda ejecutable temporal en `/private/tmp/ag-cross-policy-probe` precalentó primero un input con `.viewValue` o `.environment`, y luego consultó `compareValues(..., options: 0x103)` dos veces para el mismo tipo. Comando: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift run -c release --disable-sandbox --package-path /private/tmp/ag-cross-policy-probe --scratch-path /private/tmp/ag-cross-policy-probe/scratch`. Salida: `after viewValue: false true` y `after environment: false true`. Es decir, ninguno de esos dos comparadores marca como lista la caché que usa después la ruta `@State`; la primera comparación de `0x103` sigue cayendo a bytes.

La inspección del código explica el resultado: `ComparisonLayoutCache` sólo se consulta en `compareValues(_:_:options:)` para modo 3 con `.copyOnWrite`; `ValueComparator.make(.viewValue)` usa un plan y `.environment` usa `bitwiseEqual || byState`, sin consultar esa caché. Por ello, el modelo actual coincide con el nativo en `viewValue → @State` para Array, pero diverge en `environment → @State`: el motor conservaría la pasada fría `1/0/0`, mientras el nativo midió `0/0/0` en `@State` después de environment. Esta última cuenta del motor se deduce de la prueba de la caché (`false true`) y de `StoredLocation.applyWrite`; no se ejecutó un host SwiftUICore completo en esta sonda.

**Siguiente corrección a probar, todavía no aplicada:** integrar el precalentamiento del camino environment con la misma disponibilidad por tipo que consulta `@State`, conservando la pasada fría que el propio environment muestra cuando empieza sin calentar. No se debe extender ese calentamiento a `.viewValue` para Array, porque la medición nativa `vista directa → @State` mantuvo fría la escritura de `@State`. No se modificó código de producción ni se ejecutaron suites en este bloque.

## 41. Actualización de environment inicia el calentamiento asíncrono de `@State<[Int]>`

Se comparó en binarios nativos de macOS 15.8.3 (arm64) la variante `env-update` con `env-no-update`. Ambas usan el mismo montaje de `RootEnvUpdate`, `EnvReader` y `StateReader`, la misma espera inicial y el mismo layout; `env-no-update` mantiene `gen = 0` y no modifica `EnvironmentValues`. La variante `env-update` cambia el environment antes de escribir en `@State`. La sonda y el ejecutor temporales están en `/Users/erhusoft/.gemini/antigravity/brain/6ba3526e-4514-427c-9e72-61decd9ddad8/scratch/env_state_probe2.swift` y `run_ab_randomized.py`.

La matriz sin LLDB ejecutó 100 procesos nuevos por cada combinación de variante y pausa: `python3 run_ab_randomized.py` (1200 procesos en total, orden aleatorizado, semilla 42). La sonda se compiló con `swiftc -O env_state_probe2.swift -o env_state_probe2 -framework SwiftUI -framework AppKit`. Las pausas de 0,25 a 2 ms se implementan convirtiendo milisegundos a microsegundos y llamando `usleep`; 0 ms no llama a `usleep`. Los controles extremos `no-parent-array` y `with-parent-array` tuvieron cinco procesos nuevos cada uno. También se hizo un control separado bajo LLDB, dos procesos nuevos por variante a 0 ms; esos conteos no se mezclan con la matriz sin depurador.

En la matriz sin LLDB, `STATE_COUNTS[0]` es un **indicador indirecto** de la primera comparación fría: `1` indica que el body de estado se ejecutó en la primera escritura; `0` indica que no se ejecutó. El descriptor no se leyó directamente en estos procesos.

| Pausa | `env-update`: frío indirecto | `env-update`: caliente indirecto | `env-no-update`: frío indirecto | `env-no-update`: caliente indirecto |
|---:|---:|---:|---:|---:|
| 0 ms | 36/100 (36%) | 64/100 (64%) | 100/100 (100%) | 0/100 (0%) |
| 0,25 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 0,5 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 0,75 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 1 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |
| 2 ms | 0/100 (0%) | 100/100 (100%) | 100/100 (100%) | 0/100 (0%) |

`ENV_BODY` fue 1 en 100/100 procesos `env-update` y 0 en 100/100 `env-no-update`; todos terminaron con código 0. En controles extremos, `no-parent-array` fue frío en 5/5 (`STATE_COUNTS=[1,0,0]`) y `with-parent-array` caliente en 5/5 (`[0,0,0]`), consistente con el calentamiento síncrono por el recorrido de layout observado en §40.

### Evidencia dinámica bajo LLDB

En los dos procesos `env-update`, `EnvironmentBox.update` (`0x1e7694e80`) llamó a `_AGCompareValues` con `x2=0x20fe883a8` y `w3=0x103`; `TypeDescriptorCache::fetch` (`0x1b1a62c90`) consultó `key=0x20fe883ab`, `HeapMode=0`, y devolvió `desc=0` (miss que deja la entrada pendiente). La primera escritura de `@State` consultó esa misma clave y todavía encontró `desc=0` bajo la sobrecarga del depurador. En los dos procesos `env-no-update` no hubo fetch previo desde `EnvironmentBox.update`; `@State` hizo su propio miss. LLDB confirma el origen de la solicitud, pero altera el tiempo de la cola, por lo que sus resultados temporales no representan la matriz nativa sin depurador.

### Conclusión y alcance

Para este fixture de `[Int]`, la actualización real de environment inicia la preparación asíncrona del descriptor compartido que luego consulta `@State`. Sin actualización, dejar pasar el mismo intervalo no calentó el tipo en 600/600 procesos. Con actualización, el indicador de `@State` fue caliente en 500/500 procesos para pausas de 0,25–2 ms; a 0 ms hubo una carrera observable, con 36/100 frías y 64/100 calientes. Esto respalda que el resultado depende de cuándo termina `TypeDescriptorCache::drain_queue`.

La causa dinámica de la solicitud queda respaldada por el backtrace LLDB de `EnvironmentBox.update` hacia el fetch. En los procesos sin LLDB, frío/caliente se infirió del contador de `body`; las tasas son las observadas en 100 repeticiones por celda en esa máquina y no establecen un límite universal de tiempo. El hallazgo se limita a `[Int]` y a esta ruta de environment; no se midieron otros tipos. No se modificaron archivos del motor ni se ejecutaron suites.

## 42. Diagnóstico de las 47 semillas divergentes de `VALUES` (2026-12-01)

Sobre el estado post Bloques A+B+C (`AttributeGraph` `gpt/continuacion` `4d4a7e8` + cambios locales), las 46 diferencias de `VALUES` en Debug y 14 en Release del reporte `/private/tmp/ag-fuzzer-abc/` corresponden a **47 semillas únicas**, todas `counter_only` en `val_rd` (`final_val_same = true`), **24 de `Double`** (`0.0/-0.0` en 20 y `nan/nan` en 4: `3016, 3866, 203590, 204173`) y **23 de `[Int]`** (`[1,2]` o `[1,2,3]`), todas sobre entradas creadas con `Attribute(value:)`.

- **Repetición aislada (`FUZZ_COUNT=1`):** Debug `44/47`, Release `19/47` (variación entre corridas en procesos nuevos).
- **Bloques históricos (`FUZZ_COUNT=250`, 26 bloques en `/tmp/verify_values/results_ac.json`):** Debug **`47/47`** (todas persisten), Release **`28/47`** (**24/24 `Double`** + **4/23 `[Int]`**: `1164, 2231, 2359, 4447`; las otras 19 de `[Int]` coinciden en Release `-O` porque los literales repetidos de `GraphFuzzerExt.swift:424` comparten buffer inmortal).
- **Sonda externa de precalentamiento (`/tmp/verify_values/prewarm_probe`, nativo `AttributeGraph` 15.8.3, sin editar `GraphContinuationProbe`):**
  - `cold-dbl`: `0.0 → -0.0` da `ec=2`; `warm-same-dbl-0x103` (`compareValues(..., 0x103)` + 50 ms): `0.0 → -0.0` da `ec=1` y `nan → nan` suma `+1`; `warm-other-arr-test-dbl`: `ec=2`.
  - `cold-arr`: `[1,2]` fresco da `ec=2`; `warm-same-arr-0x103`: `ec=1`; `warm-other-dbl-test-arr`: `ec=2`.
- **Reclasificación:** `Attribute(value:)` nativo (`External<T>`, `0x80000103`) no es `.bitwise` permanente como se modeló en `4d4a7e8`; compara por bytes solo en frío y transiciona a `Equatable.==` en caliente. Las 47 divergencias de `VALUES` son **0 diferencias del algoritmo del grafo** y ocurren exactamente cuando el descriptor nativo se calienta mientras el motor mantiene `.bitwise`. No se modificó código de producción, pruebas ni corpus.

## 43. `Attribute(value:)` vuelve a `equatableAlways` tras la matriz de VALUES (2026-12-01)

La sección 42 identifica que las 47 divergencias de contador se explican por mantener `.bitwise` permanente en el motor mientras el nativo transiciona de bytes en frío a `Equatable.==` al quedar listo el descriptor. Para decidir la política se probó en una copia temporal de `AttributeGraph` el cambio aislado de `.bitwise` a `.equatableAlways` en `Attribute(value:)`.

En esa copia, las 219 semillas únicas persistentes coincidieron con el nativo con `AG_ASYNC_LAYOUTS=0` en Debug y Release. En la campaña `VALUES` de 10.000 operaciones, `.equatableAlways` dio 0 diferencias frente a esa configuración determinista. Frente al nativo normal (`FUZZ_COUNT=1`) quedaron 177 diferencias en Debug y 177 en Release, todas `ec-only`; no hubo diferencias de valor, estructura ni terminación. La evaluación completa en la copia temporal pasó 899/899 pruebas en Debug y 898/898 en Release; `HotReadPerformanceTests` pasó el umbral de Release en las cuatro mediciones reportadas. Los resultados normales siguen sujetos al orden de finalización de la cola asíncrona nativa.

Con esa evidencia, `Attribute(value:)` se cambió a `.equatableAlways`. La comparación queda alineada con el modo nativo configurado (`0x103`); el motor actual no reproduce una transición de descriptor frío a caliente idéntica al caché asíncrono nativo. Por ello, las diferencias `ec-only` de la campaña normal no se consideran cerradas por este cambio y requieren caracterización separada.

**Verificación en el checkout real (`gpt/continuacion`, con los cambios locales existentes):** primero se añadió `AppleCreationAPITests.aValueAttributeUsesEquatableAlwaysForWrites` y se comprobó que falla antes del cambio (`0.0 → -0.0` incrementaba la versión y reemplazaba el valor). Después del cambio, la prueba focalizada junto con `AppleCreationAPITests`, `EquatableAlwaysTests` y `CompareValuesTests` pasó: **26/26 en Debug y 26/26 en Release**. La suite completa pasó **900/900 en Debug**. En Release la suite completa registró dos fallos de umbral de tiempo bajo carga (`IndirectRedirectPerformanceTests`: 248,39 ms frente a 200 ms; `MultiThreadContextPerformanceTests`: 1246,11 ms frente a 200 ms); al repetir esas dos suites junto con `HotReadPerformanceTests` de forma aislada, pasaron **4/4 pruebas**, con 75,08 ms en redirecciones, 53,05 ms en concurrencia y lecturas calientes de 142,42/145,29 ms. No se cambió la implementación para ocultar ni relajar esos umbrales.

El fuzzer de 10.000 operaciones y las 219 semillas se ejecutaron en la copia temporal con exactamente el mismo cambio de política, no se reconstruyeron en este checkout. Sus resultados se conservan arriba como evidencia del experimento; una campaña desde el checkout actual queda como verificación posterior si se quiere renovar los artefactos del fuzzer.
