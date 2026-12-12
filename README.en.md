# SwiftAttributeGraph

**The prototype phase of this engine is closed.** The official engine is now **AtomicGraph**, which is being ported to C++ and Rust. This repository no longer contains the engine code: it only keeps what serves as a reference and a demonstration.

Español: [README.md](README.md)

## What is here

- **GraphView Studio** (`GraphViewStudio/`): the macOS AppKit application we used to explore graphs and to show how the engine is integrated. Its source code is the reference for that integration.
- **TaskFlow sample map** (`Samples/GraphViewStudio/TaskFlow/taskflow.json`): the map that GraphView Studio opens to test it.
- **Compiled application** (see the releases section): `GraphView Studio.app` for macOS 14 or later, universal (Apple Silicon and Intel).

## Important: the source code does not build on its own

`GraphViewStudio/Package.swift` depends on the engine through a local path (`../../AttributeGraph`), and that engine is no longer in this repository. The source code is therefore useful to read how the integration works, but **it cannot be built from here**. To try the application, use the compiled build from the release.

## Functional parity with Apple's AttributeGraph

For the scenarios we measured, the engine produces the same values as Apple's native AttributeGraph (macOS 15.8.3, arm64):

- **Tests:** 1438 tests in Debug and Release, 0 failures, 4 known issues.
- **Oracle:** 239 direct traces match the native engine, in Debug and in Release.
- **SwiftUI replay:** 15 recordings (animation, lazy, list, navigation and transitions) replayed without replay errors.

Known differences remain in the internal order of trace events (subgraph invalidation and the order in which edges are released). They do not change the values observed in the measured scenarios. Windows is not verified.

This is the state of the prototype. The official engine continues as AtomicGraph (C++ and Rust).

## Status

- Experimental distribution: ad hoc signature, without Apple notarization. macOS may block the first launch; in that case, open the app from the context menu with **Open**.
- The prototype engine receives no further changes. Development continues in AtomicGraph.
