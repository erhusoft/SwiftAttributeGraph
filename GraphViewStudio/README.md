# GraphView Studio

GraphView Studio es una aplicación AppKit para macOS que permite explorar grafos, analizar código Swift y diseñar
flujos de pantallas. Está construida sobre **SwiftAttributeGraph**: el modelo y la simulación del grafo usan
`Attribute` y `Rule`, y los contadores de reglas (⌥⌘D) muestran qué se recalcula con cada cambio.

**Distribución experimental: firma ad hoc, sin notarización de Apple.** Esta versión se comparte para evaluación
y pruebas; puede contener errores y macOS puede bloquear su primera apertura. La firma ad hoc no acredita la
identidad del desarrollador ante Apple.

La aplicación requiere **macOS 14 o posterior**. El empaquetado puede generar un binario universal para
**Apple Silicon (arm64) e Intel (x86_64)**. Esta aplicación es para macOS; la compatibilidad Windows del motor
SwiftAttributeGraph no implica que la interfaz AppKit funcione en Windows.

## Descargar e instalar la aplicación

La aplicación se puede distribuir como un ZIP adjunto en las
[Releases de SwiftAttributeGraph](https://github.com/erhusoft/SwiftAttributeGraph/releases).
Cuando haya una versión publicada, descarga su archivo `GraphView-Studio-<version>.zip`, descomprímelo y mueve
`GraphView Studio.app` a Aplicaciones. Los archivos automáticos **Source code (zip/tar.gz)** de GitHub contienen el
código del repositorio en esa etiqueta; el instalable es el ZIP de GraphView Studio adjuntado por el autor.

Abrir mapas JSON, importar notas y diseñar flujos en la aplicación precompilada no requiere compilar el SDK.
La verificación de llamadas con el compilador y la apertura de archivos en Xcode requieren las herramientas de
Swift/Xcode correspondientes, además del acceso a los fuentes del proyecto analizado.

Esta edición se distribuye con **firma ad hoc y sin notarización**. No necesitas una membresía Apple Developer
para descargarla o usarla. El permiso de apertura se concede en tu propio Mac, siguiendo los pasos de abajo.

### Si macOS bloquea la primera apertura

Aplica estos pasos solo si confías en el archivo descargado de las Releases oficiales del proyecto y el aviso se
refiere a un desarrollador no identificado o a que Apple no puede verificar la app:

1. Intenta abrir `GraphView Studio.app` desde Finder y cierra el aviso conservando la aplicación.
2. Abre **menú Apple ▸ Configuración del Sistema ▸ Privacidad y seguridad**.
3. En la sección de seguridad, busca el bloqueo de GraphView Studio y pulsa **Abrir de todos modos**.
4. Confirma con **Abrir** y autentícate si macOS lo solicita.

macOS guarda una excepción para esa app y normalmente podrás abrirla después con doble clic. No desactives
Gatekeeper ni cambies la seguridad global del equipo. Si el aviso indica que la app está dañada o dañará tu equipo,
no lo trates como el mismo bloqueo: detente y comunícalo al proyecto. En equipos administrados, consulta al
administrador si la opción de apertura no está disponible.

Referencia: [Apple: abrir apps de forma segura en el Mac](https://support.apple.com/en-us/102445).

## Qué permite hacer

- Explorar grafos con las vistas Global, Local, Groups, 3D, History y Memory, y recorrer llamadas con Tree.
- Crear y editar mapas, agrupar nodos, personalizar tipos y apariencias, buscar rutas y exportar imágenes o JSON.
- Analizar carpetas de código Swift y actualizar el mapa cuando cambian los archivos.
- Importar carpetas de notas Markdown con enlaces `[[nota]]`.
- Diseñar pantallas, triggers y cadenas de acciones en Flow, junto al mapa obtenido del código.

### Diseñar con Flow

Flow representa pantallas como tarjetas y las transiciones como flechas. La Library ofrece pestañas
All/Screens/Triggers/Actions, búsqueda y grupos de piezas. Puedes agregar piezas con un clic o arrastrarlas al
flujo; un doble clic agrega una sola vez. **A** o el botón **+** morado junto a la selección abre Quick Add.

El generador muestra debajo de cada trigger las llamadas, condiciones y esperas que detecta en Swift.
El chevrón del trigger muestra u oculta sus pasos de código. Las cadenas largas se pliegan al cargar y
el inspector permite leerlas completas. Flow muestra el cuerpo de un helper cuando la llamada tiene un
destino único confirmado por el mapa y lo despliega una vez por trigger. Los pasos del código son de solo
lectura. Desde una fila de código, Quick Add añade un paso planeado al trigger.

Flow muestra como espera las llamadas a `Task.sleep(nanoseconds:)`, `Task.sleep(for:)` y
`Thread.sleep(forTimeInterval:)`. Si puede leer la duración de un literal, indica los segundos. Si depende
de una expresión, muestra esa expresión. Los mapas anteriores con datos de flujo conservan las llamadas
y las ramas. Regenera el mapa desde Swift para incorporar la información de las esperas.

Los elementos planeados se distinguen en morado con trazos discontinuos. Usa el menú contextual de un trigger o
paso planeado para duplicarlo con sus descendientes, renombrarlo, desactivarlo, comentarlo o plegarlo. Las filas de
Else y On Complete se pueden plegar por separado. **⌘D** duplica, **⌘R** renombra, **D** activa o desactiva y
**Return** pliega. Un paso plegado conserva su comportamiento y un paso desactivado omite toda su rama.
Puedes marcar una pantalla como inicio desde sus detalles o su menú contextual.

#### Datos y lógica

- **Variables** abre el editor de valores iniciales del proyecto. Escribe una asignación por línea, por ejemplo
  `loading = false` o `delay = 0.25`. Cada valor puede referirse a variables declaradas en líneas anteriores.
- **Set Variable** actualiza una variable existente. **Condition** ejecuta Then o Else según una expresión booleana.
  El botón **ƒx** abre un editor con previsualización a partir de los valores iniciales. Puedes usar literales de
  número, texto entre comillas, `true`, `false`, `null`, listas JSON de valores escalares, paréntesis, comparaciones,
  aritmética, concatenación y operadores lógicos como `!`, `&&` y `||`.
- **Delay** acepta segundos como literal o expresión. **Loop** repite sus pasos un número entero de veces o recorre
  una lista. El bloque expone `loopIndex` desde cero y `loopValue` con el elemento o el índice de cada vuelta.
  **Animate** configura duración y curva y ejecuta la rama **On Complete** al terminar en el reloj virtual.
- **Timer** configura un intervalo y si se repite, con un `timerTick` desde uno. **Drag** y **Scroll** reciben
  desplazamientos en puntos a través de `dragX` y `dragY`, o `scrollX` y `scrollY`.

Agrega **Call Function** desde Library, Quick Add o el inspector. **Choose Function…** busca por nombre cualificado,
firma o archivo. Configura las expresiones de los argumentos, una variable de resultado opcional y la expresión de
retorno simulado. Un retorno puede usar `arg1`, `arg2` y los siguientes argumentos. Si existe un único retorno
simulado para la misma función, las llamadas sin uno propio lo reutilizan. Usa `null` como retorno simulado para
una llamada sin resultado. Al regenerar el mapa el inspector conserva la referencia guardada si su declaración ha
dejado de estar disponible.

#### Probar una interacción

Abre **Simulator** en la barra de Flow. Por omisión usa el inicio del proyecto y también permite empezar en otra
pantalla. Selecciona un trigger y usa **Run** o **Step**. Para Drag y Scroll puedes usar el área de gestos o introducir
los desplazamientos. **Next Timer** avanza al próximo tick. El simulador muestra la pantalla y presentación activas,
variables, alertas y una traza que identifica las llamadas simuladas y los errores. **Stop** cancela las cadenas y
los temporizadores pendientes. **Reset** carga el diseño planeado actual y restablece el reloj y las variables.

Por ejemplo, en un botón de carga agrega `Set Variable: loading = true`, selecciona `HTTPClient.fetchTasks()`
en Call Function y guarda el resultado en `loaded`. Asigna `true` o `false` al retorno simulado para probar
`Condition: loaded` con Open Page en Then y Show Alert en Else. Termina la cadena con `loading = false`.
Declara ambas variables en **Variables** antes de probar el botón.

El simulador ejecuta el diseño planeado con un máximo de 500 iteraciones por Loop y 2.000 pasos por ejecución.
Los pasos importados de Swift siguen disponibles para inspección. Las llamadas Swift y las URL se representan en la
traza, y Animate representa el tiempo y la continuidad de las acciones. GraphViewStudio no renderiza las vistas del
proyecto ni reproduce los controles o efectos nativos de iOS.

**Save as prefab…**, en los detalles o el menú contextual de una pantalla o evento, guarda una pieza reutilizable.
Un prefab de pantalla conserva su nombre y sus triggers planeados con sus cadenas; un prefab de trigger conserva
su tipo, título y cadena planeada. Aparecen en **My prefabs** dentro de Library y en el contexto correspondiente de Quick Add.
Cada inserción crea IDs nuevos y conserva los parámetros, comentarios y estados de los pasos. Las expresiones
usan las variables del proyecto que recibe el prefab. Los destinos de navegación se buscan por nombre entre las pantallas del flujo actual.
Las llamadas conservan su firma y se enlazan cuando el mapa receptor ofrece una coincidencia única. Si hay varias o
ninguna, puedes elegir la función en el inspector. Los chips propios permiten Rename… y Delete con confirmación.

Los diseños y las posiciones de las tarjetas se guardan por proyecto en UserDefaults, separados del archivo del
mapa. Los prefabs se guardan para toda la aplicación bajo `UserFlow.prefabs`. **Exportar el JSON del mapa no exporta
el diseño de Flow ni la biblioteca de prefabs.** Ejemplo de mapa: [TaskFlow](Samples/TaskFlow/taskflow.json).

## Compilar y ejecutar desde los fuentes

Requiere macOS 14+, Xcode con una toolchain Swift 6 compatible con las dependencias y acceso a Internet para
resolverlas la primera vez. `Package.swift` fija swift-syntax en `601.0.1` e IndexStoreDB en una revisión de
`swift-6.2.4-RELEASE`; la biblioteca de indexación cargada debe ser compatible con esa revisión.

El paquete utiliza una dependencia local `.package(path: "../../AttributeGraph")`. Conserva esta estructura:

```text
Frameworks Swift/
├── AttributeGraph/
│   ├── Package.swift
│   └── Sources/
└── tools/
    └── GraphViewStudio/
        ├── Package.swift
        ├── Sources/
        ├── Tests/
        ├── Samples/
        └── Packaging/
```

Desde la raíz del SDK:

```bash
cd tools/GraphViewStudio
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift run "GraphView Studio"
```

La descarga del repositorio del motor por sí sola no proporciona este paquete externo ni recrea esa estructura.
Mover GraphViewStudio a otra ubicación requiere adaptar la dependencia local y revisar la localización del catálogo
de fuentes; el ZIP precompilado no necesita esa estructura para abrir mapas.

### Pruebas

Desde `tools/GraphViewStudio`:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test -c release
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --filter FlowPrefabTests
```

Algunas pruebas de integración y benchmarks necesitan activarse explícitamente mediante variables de entorno;
consulta sus mensajes de omisión. La prueba de primer frame con enlaces superpuestos puede ser sensible a la carga
del equipo. Los recorridos y las copias de cadenas de Flow usan estructuras iterativas, incluidos los prefabs.

## Generar el empaquetado

El script [Packaging/make-app.sh](Packaging/make-app.sh) compila en Release, genera el icono, ensambla el bundle,
lo firma y crea el ZIP. Para esta versión experimental, deja `SIGN_IDENTITY` vacío para utilizar firma ad hoc,
incluso si tu entorno tiene configurado otro certificado. Ejecuta manualmente desde el paquete:

```bash
SIGN_IDENTITY="" VERSION=1.0 Packaging/make-app.sh
SIGN_IDENTITY="" ARCH=native VERSION=1.0 Packaging/make-app.sh
```

El primer comando genera ambas arquitecturas; el segundo solo la arquitectura del equipo donde se compila.
Las salidas son `dist/GraphView Studio.app` y `dist/GraphView-Studio-1.0.zip`. El script reemplaza el bundle anterior
y el ZIP de la misma versión. El éxito del build universal no sustituye probar la aplicación en ambas arquitecturas.

Como alternativa para una futura distribución con Developer ID, puedes firmar con un certificado instalado en el
llavero; este paso no forma parte de la edición experimental con firma ad hoc:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" VERSION=1.0 Packaging/make-app.sh
```

Con `SIGN_IDENTITY`, el script activa hardened runtime y timestamp al firmar. Sin esa variable utiliza firma
ad hoc. **El script no envía la app a notarización ni adjunta el ticket de notarización.** La notarización y la
creación del ZIP definitivo después de adjuntar el ticket son pasos adicionales. No modifiques el bundle después
de firmarlo sin volver a firmar y verificar.

## Publicar desde SwiftAttributeGraph

**Sí: GraphView Studio puede publicarse como un adjunto binario en una Release del repositorio
[erhusoft/SwiftAttributeGraph](https://github.com/erhusoft/SwiftAttributeGraph), aunque sus fuentes estén fuera del
repositorio.** GitHub permite adjuntar binarios a Releases y gestionarlas con permisos de escritura.
Cada adjunto debe ocupar menos de 2 GiB. Véase [GitHub: acerca de las Releases](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases).

Flujo de publicación manual de la versión experimental:

1. Genera y prueba el ZIP de la versión que vas a compartir, incluyendo apertura de mapas y diseño de Flow en otro
   Mac. Comprueba también la verificación opcional con el compilador en una instalación compatible de Xcode.
2. Conserva la firma ad hoc y declara expresamente **“Versión experimental, con firma ad hoc y sin notarización de
   Apple”**. Esta publicación no requiere completar la notarización. El script actual empaqueta el ejecutable y el
   icono; prepara también las licencias y avisos de la aplicación y de
   las dependencias redistribuidas, incluidos SwiftAttributeGraph, swift-syntax e IndexStoreDB.
3. Calcula el SHA-256 del ZIP definitivo y consérvalo en las notas o en un archivo adjunto:

   ```bash
   shasum -a 256 dist/GraphView-Studio-1.0.zip
   ```

4. Abre [la creación de una Release](https://github.com/erhusoft/SwiftAttributeGraph/releases/new), elige el commit del
   motor utilizado y una etiqueta propia de la herramienta, por ejemplo `graphview-studio-v1.0-experimental`, con
   título `GraphView Studio 1.0 — Experimental`. Esto distingue sus versiones de las del paquete SwiftAttributeGraph.
5. Adjunta `GraphView-Studio-1.0.zip` e identifica la publicación como **pre-release**. Indica macOS mínimo,
   arquitecturas incluidas, **firma ad hoc, sin notarización**, requisitos del análisis con compilador y checksum.
   Incluye las instrucciones de apertura de este README. Guarda primero un borrador para revisar los adjuntos.
6. Publica la Release cuando hayas verificado esos datos y utiliza su enlace en la documentación de descargas.

El bundle y el ZIP se distribuyen como adjuntos; no hace falta incorporarlos al historial Git del motor ni cambiar
su `Package.swift`. La etiqueta identifica el commit del motor, pero **no versiona los fuentes externos de
GraphViewStudio**: registra también su revisión o adjunta una copia identificable de esos fuentes si quieres que
la app se pueda reconstruir.

Texto base para las notas de la Release (completa las arquitecturas comprobadas y el checksum del ZIP definitivo):

> **GraphView Studio — versión experimental para macOS 14 o posterior.**
>
> Esta versión se distribuye con firma ad hoc y sin notarización de Apple. macOS puede bloquear la primera apertura;
> consulta la sección «Si macOS bloquea la primera apertura» del README. Se comparte para evaluación y pruebas y
> puede contener errores. Las notas de esta Release indican las arquitecturas incluidas y el SHA-256 de la descarga.

Una futura edición firmada con Developer ID y notarizada puede seguir el procedimiento de
[notarización de Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

### Límites actuales del bundle

- `make-app.sh` no incluye los fuentes del SDK ni mapas de ejemplo como recursos de la aplicación. El catálogo
  Full Framework se calcula leyendo los fuentes locales de SwiftAttributeGraph mediante una ruta derivada de
  `#filePath`; puede quedar vacío en otro equipo. Los mapas que abras o generes tienen su propio contenido.
- IndexStoreDB se enlaza en la aplicación, pero `libIndexStore.dylib` se localiza y carga desde la toolchain activa
  cuando se solicita verificar llamadas. Esa biblioteca no se copia al bundle. La compatibilidad de la toolchain
  del destinatario debe comprobarse; si no está disponible, el análisis puede continuar con la estimación sintáctica.
- Los diseños, posiciones y prefabs de tu UserDefaults no se incluyen en el ZIP. Cada instalación conserva sus
  propios datos locales.

## Fuentes de grafos

El estudio trabaja con un modelo neutral (`GraphDocument`: nodos, enlaces, tipos y grupos). Cada fuente produce
ese mismo modelo:

| Fuente | Menú | Nodos | Enlaces |
| --- | --- | --- | --- |
| Código Swift (swift-syntax) | File ▸ Map Swift Code… | Archivos y declaraciones, con un tipo por clase de declaración | `contains`, `extends` y llamadas `call` o `possible call` |
| Grafo JSON | File ▸ Open Map… | Los definidos en el archivo | Los definidos en el archivo |
| Carpeta Markdown | File ▸ Import Notes Folder… | Cada `.md` o `.markdown`, agrupado por carpeta; los destinos ausentes son nodos `unresolved` | `[[nota]]`, `[[nota\|alias]]` y `[[nota#sección]]` |

File ▸ Export Graph as JSON… (⇧⌘E) escribe el formato neutral. Un archivo abierto en ese formato vuelve a guardarse
en él; también se usa al guardar con extensión `.graph.json`. Los demás mapas conservan el formato anterior de
mapa de proyecto.

### Resolución de llamadas: sintaxis y compilador

El análisis sintáctico funciona sobre carpetas de código aunque todavía no compilen. Resuelve nombres mediante
funciones locales, el tipo contenedor con sus extensiones y supertipos, y el nivel superior; considera receptores
`self.`, `super.` y `Type.`, tipos escritos o inferidos en casos sencillos, etiquetas de argumentos, valores por
defecto y trailing closures. Cuando el tipo de un receptor no se conoce (`values[0].f()`), conserva los candidatos
compatibles como `possible call`. Las llamadas sin destino dentro del proyecto aparecen en `unresolvedCalls`.

**La integración de IndexStoreDB ya está implementada.** La opción
“Verify calls with the compiler (builds the package; can be slow)” solicita compilar el paquete Swift e indexar sus
referencias con la toolchain activa. Si se omite el paso, falla la compilación o faltan herramientas, el análisis
continúa con la resolución sintáctica e indica la razón; los archivos no cubiertos por el índice también pueden
estimarse por sintaxis. Durante la verificación, ⌘. permite omitir el paso del compilador.

La app usa IndexStoreDB directamente; no necesita iniciar un servidor SourceKit-LSP.

## Formato JSON neutral

```json
{
  "format": "graphviewstudio.graph",
  "version": 1,
  "title": "Services",
  "nodeTypes": [
    { "id": "service", "name": "Service", "color": "#3478F6", "shape": "hexagon", "symbol": "gearshape.fill" },
    { "id": "store", "name": "Store", "shape": "square", "symbol": "cylinder.fill" }
  ],
  "linkTypes": [
    { "id": "calls", "name": "Calls" },
    { "id": "reads", "name": "Reads", "color": "#2ECC71", "dashed": true }
  ],
  "nodes": [
    { "id": "web", "label": "Web", "type": "service", "group": "Frontend", "summary": "The public site." },
    { "id": "api", "label": "API", "type": "service", "group": "Backend",
      "source": { "path": "Sources/API/Server.swift", "line": 12 }, "properties": { "owners": ["platform"] } },
    { "id": "db", "label": "Database", "type": "store", "group": "Backend", "color": "#9B51E0", "x": 420, "y": 180 }
  ],
  "links": [
    { "from": "web", "to": "api", "type": "calls", "label": "HTTPS" },
    { "from": "api", "to": "db", "type": "reads" }
  ]
}
```

| Campo | Obligatorio | Significado |
| --- | --- | --- |
| `format`, `version` | Sí | `"graphviewstudio.graph"` y `1`. |
| `title` | Sí | Nombre del grafo. |
| `origin` | No | Carpeta de origen utilizada para regenerar el mapa. |
| `nodeTypes[]` | Sí | `id`, `name` (por defecto `id`), `color`, `shape` y `symbol`. Formas: `circle`, `square`, `diamond`, `hexagon`, `triangle`; por defecto `circle`. |
| `linkTypes[]` | Sí | `id`, `name`, `color`, `dashed` (por defecto `false`) y `directed` (por defecto `true`). |
| `nodes[]` | Sí | `id` único, `label` (por defecto `id`), `type` declarado y, opcionalmente, `group`, `summary`, `source` (`path`, `line`), `properties` (listas de cadenas), `x` e `y` juntos, `color` y `symbol`. |
| `links[]` | Sí | `from`, `to` (IDs de nodos), `type` y, opcionalmente, `label`. |

Los colores se expresan como `#RRGGBB`. Si un tipo de nodo no tiene color se utiliza el del grupo. Los valores
propios del nodo prevalecen sobre los de su tipo. Se ignoran los campos desconocidos y se rechazan IDs duplicados,
enlaces a nodos ausentes, tipos no declarados y colores inválidos con un mensaje explicativo.

Los tipos integrados `file`, `function`, `node`, `contains`, `calls` y `connection` no necesitan declararse en los
mapas antiguos de proyecto; un archivo neutral declara los tipos que utiliza.

## Apariencia, fuentes y navegación

- **Tipos y apariencia.** La sección APPEARANCE del inspector permite cambiar el tipo del nodo; Edit Type… modifica
  su forma, color y SF Symbol. El color y símbolo propios del nodo prevalecen sobre los del tipo.
- **Catálogo del motor.** Full Framework ejecuta `FrameworkCatalogGenerator` sobre los fuentes de SwiftAttributeGraph
  al utilizarse por primera vez. Cada archivo es un nodo, agrupado por su carpeta, con referencias entre archivos.
  Requiere que esos fuentes estén accesibles; no es un catálogo incorporado al bundle.
- **Open in Xcode.** El inspector o ⌘-clic sobre un nodo ejecuta `xed --line <n> <file>` para mapas generados desde
  fuentes disponibles localmente.
- **Ruta más corta.** Paths ▸ Find Path From Selection permite elegir origen y destino. El inspector enumera la ruta
  sobre los enlaces visibles y el grafo la resalta; primero se respeta la dirección de los enlaces y, si no hay
  ruta dirigida, se buscan conexiones ignorando su dirección. La contención se excluye.
- **Reanálisis en vivo.** FSEvents observa la carpeta de fuentes de un mapa generado. `SwiftScanCache` vuelve a
  analizar los archivos modificados y conserva posiciones, colores, nodos manuales, conexiones, tipos y filtros.
  Los errores de sintaxis mantienen el último mapa válido. Regenerate from Sources… reemplaza los cambios manuales.
