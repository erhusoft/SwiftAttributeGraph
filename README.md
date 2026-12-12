# SwiftAttributeGraph

**La fase prototipo de este motor está cerrada.** El motor oficial a partir de ahora es **AtomicGraph**, que se porta a C++ y Rust. Este repositorio ya no contiene el código del motor: solo lo que sirve de referencia y de demostración.

## Qué hay aquí

- **GraphView Studio** (`GraphViewStudio/`): la aplicación AppKit para macOS que usamos para explorar grafos y para mostrar cómo se integra el motor. Su código fuente es la referencia de esa integración.
- **Mapa de ejemplo TaskFlow** (`Samples/GraphViewStudio/TaskFlow/taskflow.json`): el mapa que se abre en GraphView Studio para probarlo.
- **Aplicación compilada** (ver la sección de releases): `GraphView Studio.app` para macOS 14 o posterior, universal (Apple Silicon e Intel).

## Importante: el código fuente no compila por sí solo

`GraphViewStudio/Package.swift` depende del motor por ruta local (`../../AttributeGraph`), y ese motor ya no está en este repositorio. Por eso el código fuente sirve para leer cómo se integra, pero **no se puede compilar desde aquí**. Para probar la aplicación, usa el compilado de la release.

## Estado

- Distribución experimental: firma ad hoc, sin notarización de Apple. macOS puede bloquear la primera apertura; en ese caso, ábrela desde el menú contextual con **Abrir**.
- El motor de prototipo no recibe más cambios. El desarrollo continúa en AtomicGraph.
