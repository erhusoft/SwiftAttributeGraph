# SwiftAttributeGraph

A high-performance, zero-recursion reactive attribute graph engine written in pure Swift, engineered from scratch to serve as the core computation engine for declarative UI frameworks (such as SwiftUI/SwiftUICore) on **macOS** and **Windows** (ARM64 & x86_64).

> **Pure computation engine**: `SwiftAttributeGraph` has no knowledge of views, layout, drawing, or windows. It is strictly responsible for reactive dependency tracking (DAG), fine-grained version cuts, iterative lazy evaluation, and deterministic lifecycle management.

---

## Key Highlights

- **Native parity, measured and reported**: behavior is compared with Apple's `AttributeGraph.framework` (macOS 15.8.3, Apple Silicon) by running the same scenarios against both and diffing the output. The result, per area and with the known differences, is in **[COVERAGE.md](COVERAGE.md)**. The API surface follows the native Swift interface: `_AttributeBody`, `Rule`, `StatefulRule`, `RuleContext`, `ObservedAttribute`, `IndirectAttribute`, `OptionalAttribute`, `WeakAttribute`, `PointerOffset`, `withUnsafeTuple`, cached values, output values, the main-thread handler, and Swift runtime enum reflection (`forEachField`, `withUnsafePointerToEnumCase`).
- **Zero-Recursion Guarantee**: All graph mounting, traversal, transitive invalidation, breadth-first search, and lifecycle reclamation are implemented iteratively using flat stacks and explicit queues. Verified with deep dependency chains of **$\ge 20,000$ to $100,000$ levels** with zero stack overflow risk.
- **Hot Read Path ($\sim 10\text{ to }12\text{ ns}$ per read)**: measured in release mode (`-c release`), 10,000,000 warm input reads take 99 to 119 ms and 10,000,000 warm rule reads 102 to 107 ms (4 runs, Apple Silicon), that is $\sim 10\text{ to }12\text{ ns}$ per read and $\sim 85\text{ to }100\text{M}$ reads/sec per thread.
- **Deterministic Lifetime & Zero Leaks**: Every attribute is strictly bound to an owning `Subgraph`. Unmounting or invalidating a subgraph instantly detaches and clears all child attributes and dependencies, returning node counts and memory footprint cleanly to baseline.
- **Cross-Platform by Design**: Fully self-contained pure Swift implementation. Platform-specific concerns (such as Thread-Local Storage and synchronization locks) are isolated:
  - macOS/Linux: `pthread_key_t` and `pthread_mutex_t`.
  - Windows: Win32 `WinSDK` (`TlsAlloc`/`TlsGetValue`/`TlsSetValue` and `SRWLOCK`).
  - Architecture-neutral: no fixed pointer-size assumptions.
  - **Verification status:** the checks described in this repository (test suite, native comparison, fuzzer) were run on **macOS arm64**. The Windows code paths are written but are not covered by those checks.

---

## Status

| | |
|---|---|
| Native parity (oracle of 211 scenarios) | **All 211 identical** (debug and release, 3 repeats each) |
| Differential fuzzer against the native framework | 0 differences in 55,000 random subgraph hierarchies |
| Public API of the native Swift interface | Compile audit: 177 of the 188 function and property references of the native interface resolve; the other 11 are debug, profiling, tracing and tree recording, and `Graph.typeIndex`, which are out of scope. Every public declaration is documented. See [COVERAGE.md](COVERAGE.md) |
| Unit tests | 867 (`swift test`), including stack-depth and performance tests |
| Still open or never measured | Listed in [COVERAGE.md](COVERAGE.md): creation with no current subgraph, deferral of invalidations during `forEach` and main-thread handlers, `Metadata.forEachField` outside structs, the effect of the `cachedValue` options, multi-thread main-thread handling, Windows |

Parity is claimed per behaviour and per evidence level, not for the framework as a whole. Read [COVERAGE.md](COVERAGE.md) before relying on a
specific API matching Apple's.

---

## Architectural Overview

`SwiftAttributeGraph` operates as a Directed Acyclic Graph (DAG) with four core primitives:

```text
 ┌───────────────┐        depends on        ┌───────────────┐
 │ InputAttribute│ <----------------------- │  RuleAttribute│
 └───────┬───────┘                          └───────┬───────┘
         │                                          │
         │ owns                                     │ owns
         ▼                                          ▼
┌───────────────────────────────────────────────────────────┐
│                          Subgraph                         │
│             (Hierarchical Lifetime & Scoping)             │
└───────────────────────────────────────────────────────────┘
```

1. **`Attribute<Value>`**: A type-safe, lightweight 32-bit handle representing a reactive node slot and generation tag.
2. **`Rule` / `StatefulRule`**: Pure or stateful computation bodies attached to attributes that lazily re-evaluate only when their observed inputs change.
3. **`Subgraph`**: The hierarchical owner of nodes and observer callbacks. Subgraphs form parent-child trees that enable instant subtree invalidation.
4. **`Graph(shared:)` / `GraphContext`**: Cross-context execution enabling shared dependency topologies with isolated execution flags and update callbacks.

---

## Comprehensive Benchmark Suites

Every figure below was measured again on **2026-11-28** with the code of this repository (commit `0e2d8ff` plus the change that lets the release test build compile, see *Running the Benchmarks*), on an Apple Silicon Mac under `-c release` (Swift 6.2.4). Timings on this machine move by tens of percent from one run to the next, so a range is given where several runs were made and the others are the median. The earlier figures of this page were taken before the page table, the node identifiers and the cancellation, indirect and cached-value fixes, and were **not** comparable with these.

### 1. Native Apple AttributeGraph vs SwiftAttributeGraph

Run with `tools/NativeProbe/Bench/bench.py`: the same workload in a probe linked to Apple's `AttributeGraph.framework` and in one linked to this engine, one warm-up and the median of 5 runs, with the same number of re-evaluations on both sides.

| Workload | N | Native Apple | SwiftAttributeGraph | Engine vs native |
|---|---|---|---|---|
| Create inputs and rules (`create-inputs-rules`) | 100,000 | $855.4\text{ ms}$ | **$44.9\text{ ms}$** | $19\times$ faster |
| Deep chain (`hot-chain`) | 100,000 | $614.6\text{ ms}$ | **$64.8\text{ ms}$** | $9.5\times$ faster |
| Fan-out | 100,000 | $408.1\text{ ms}$ | **$52.1\text{ ms}$** | $7.8\times$ faster |
| Fan-in (many to one) | 100,000 | $1,495.7\text{ ms}$ | **$32.7\text{ ms}$** | $46\times$ faster |
| Diamond layers | 100,000 | $246.2\text{ ms}$ | **$67.2\text{ ms}$** | $3.7\times$ faster |
| Equal-write cut | 100,000 | $432.1\text{ ms}$ | **$45.2\text{ ms}$** | $9.6\times$ faster |
| Display-list shape | 10,000 | $1,092.0\text{ ms}$ | **$55.2\text{ ms}$** | $20\times$ faster |
| Cold read | 5,000 | $104.3\text{ ms}$ | **$3.0\text{ ms}$** | $34\times$ faster |
| Batch writes | 10,000 | $1,422.1\text{ ms}$ | **$1,153.0\text{ ms}$** | $1.2\times$ faster |

Small workloads are not faster: at N = 1,000 the engine is slower than native in `diamond-layers` ($1.37\times$), `fan-out` ($1.32\times$), `equal-write-cut` ($1.17\times$) and `create-inputs-rules` ($1.09\times$), all under a millisecond. `subgraph-churn` is not in the table because the two sides count different numbers of re-evaluations, and the 100,000-subgraph and the 100,000-shape runs of native did not finish in 60 seconds. The ranges of every run are in the report that the script writes.

### 2. Specialized Production Benchmarks

The suites are in `Tests/SwiftAttributeGraphTests/Performance/`. Four release runs, minimum to maximum:

| Suite | Workload | Result |
|---|---|---|
| `HotReadPerformanceTests` | 10,000,000 warm input reads | $99\text{ to }119\text{ ms}$ |
| | 10,000,000 warm rule reads | $102\text{ to }107\text{ ms}$ |
| `BatchWritesPerformanceTests` | 100,000 sequential writes with dependents | $7.0\text{ to }12.2\text{ ms}$ ($\sim 8\text{ to }14\text{M}$ writes/sec) |
| | 50,000 batched writes under `withoutUpdate` | $4.8\text{ to }14.1\text{ ms}$ |
| `MemoryFootprintPerformanceTests` | 100,000 nodes across 10,000 subgraphs | $18.7\text{ to }26.6\text{ MB}$ resident ($\sim 196\text{ to }279\text{ bytes/node}$); the figure depends on what the test process allocated before |
| `IndirectRedirectPerformanceTests` | 100,000 `setSource` across 10,000 indirect attributes | $91\text{ to }100\text{ ms}$ ($\sim 0.9\text{ to }1.0\ \mu\text{s}$ each) |
| `MultiThreadContextPerformanceTests` | 800,000 evaluations on 8 threads | $61\text{ to }85\text{ ms}$ ($\sim 9.5\text{ to }13\text{M}$ evaluations/sec) |
| `DynamicEdgePruningPerformanceTests` | 250,000 edge prunes and inserts | $79\text{ to }100\text{ ms}$ ($\sim 0.32\text{ to }0.40\ \mu\text{s}$ each) |

Reclaiming a subgraph with `subgraph.invalidate()` frees every node it owns and brings `nodeCount` back to 0.

### 3. UI Stress Simulation (`tools/Benchmarks`, `StressBenchmark`)

A stress test of a reactive UI with 10,000 components and virtualized scrolling (median of 3 runs):

- **Mounting**: 10,000 components ($30,000$ reactive attributes) in **$5.9\text{ ms}$**; first frame $2.45\text{ ms}$.
- **60 frames** with 500 random state mutations each: mean latency **$0.18\text{ ms}$**, median $0.16\text{ ms}$, $p95$ $0.26\text{ ms}$, $p99$ **$0.36\text{ ms}$** (a single run reached $0.62\text{ ms}$ and a maximum of $1.9\text{ ms}$), all below the $1.6\text{ ms}$ budget of a 120 FPS frame.
- **Global theme fan-out**: one change reaching 50,000 reading rules, dirty propagation **$0.49\text{ ms}$**, complete lazy update **$4.4\text{ ms}$**.
- **Teardown**: creating 10,000 subgraphs takes $6.6\text{ ms}$ and destroying them $17.8\text{ ms}$, and the node count returns to **0**.
- **Deep chain**: a change at the start of a chain of 100,000 rules reaches the end in **$34\text{ ms}$** (budget 100 ms).
- Node and subgraph counts do not grow over 500 repeated view cycles, resident memory stays flat over 1,000,000 mutations, and structure switching leaves no leaks.

---

## Running the Benchmarks

The performance suites import the engine with `@testable`, so in release they need `-Xswiftc -enable-testing`. (With Swift 6.2.4 that build used to stop with an LLVM verifier error in `ReflectionUtilities.swift`, caused by the compiler inlining a standard-library function there; the call now goes through a function that is not inlined.)

```bash
# Hot reads, memory footprint, batch writes, multi-threaded evaluation, edge pruning and indirect redirects
swift test -c release -Xswiftc -enable-testing --filter "HotReadPerformanceTests|MemoryFootprintPerformanceTests|BatchWritesPerformanceTests|MultiThreadContextPerformanceTests|DynamicEdgePruningPerformanceTests|IndirectRedirectPerformanceTests"

# The UI stress benchmark (from tools/Benchmarks)
cd ../tools/Benchmarks
swift run -c release StressBenchmark

# Native Apple AttributeGraph against this engine (needs a Mac and the probe, see COVERAGE.md)
python3 ../NativeProbe/Bench/bench.py
```

---

## Testing

```bash
swift build
swift test                                                      # full suite (debug)
swift test -c release -Xswiftc -enable-testing --filter Depth   # stack-depth contract in release
swift test -c release -Xswiftc -enable-testing --filter Performance
```

Requirements: Swift 6 toolchain, macOS 13 or later (see `Package.swift`). The native comparison needs a Mac and a probe that links Apple's
private framework, so it is a development tool and is not part of this package; its method and results are summarised in
[COVERAGE.md](COVERAGE.md).

---

## SDK Integration

`SwiftAttributeGraph` is the foundation layer of the declarative UI SDK:

1. **`AttributeGraph`** (This project): Reactive computation DAG, change detection, and memory isolation.
2. **`SwiftUICore`**: Pure declarative types (`View`, `State`, `Binding`, `Environment`, `Layout`).
3. **`SwiftUI`**: High-level controls, scenes, and windowing backends (Direct2D/Win32 on Windows).

---

## License

Licensed under the [Apache License, Version 2.0](LICENSE). Copyright 2026 Jonathan Stasky and the SwiftAttributeGraph project authors.

You may use, modify and redistribute this software, including in commercial products, provided that you keep the copyright
notices and the [NOTICE](NOTICE) file, state the changes you made to modified files, and include a copy of the license. Contributions
are welcome under the same license with a `Signed-off-by` line; see [CONTRIBUTING.md](CONTRIBUTING.md).

This project is independent of Apple Inc. Apple, macOS, Swift, SwiftUI and AttributeGraph are trademarks of Apple Inc.
