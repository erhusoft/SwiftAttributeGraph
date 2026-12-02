# SwiftAttributeGraph

A reactive attribute graph engine written in pure Swift, made to be the computation core of a declarative UI framework (such as SwiftUI) on **macOS** and **Windows**. Its API follows Apple's `AttributeGraph.framework`, and its behaviour is compared with Apple's by running the same scenarios on both.

It is only the engine. It knows nothing about views, layout, drawing or windows: it tracks which values depend on which, recomputes only what is needed, and frees what a scope owns when the scope ends.

---

## How it works

You build a graph of **attributes**. An attribute is either an **input**, a value you write, or a **rule**, a value computed from other attributes.

- A rule is not told what it depends on: the engine records what it **reads** while it runs, and uses that as its inputs. When a rule runs again it may read different attributes, and the dependencies follow.
- Writing an input marks what depends on it as out of date, and nothing is recomputed. A rule runs when someone **reads** its value, and only if one of its inputs changed (**lazy** evaluation).
- If a rule computes the same value as before, whatever reads it is not recomputed (**cut-off**). How two values are compared (by their bytes, by `==`) is a policy of the attribute.
- Every attribute belongs to a **subgraph**. Invalidating a subgraph frees everything it owns, and the subgraphs below it.

```text
 ┌────────────┐   read by    ┌────────────┐
 │   input    │ <----------- │    rule    │
 └─────┬──────┘              └─────┬──────┘
       │ owned by                  │ owned by
       ▼                           ▼
 ┌───────────────────────────────────────────┐
 │  Subgraph   (lifetime, flags, children)   │
 └───────────────────────────────────────────┘
```

## Usage

```swift
import SwiftAttributeGraph

struct Total: Rule {
    let price: Attribute<Int>
    let quantity: Attribute<Int>
    var value: Int { price.value * quantity.value }   // what it reads becomes its inputs
}

let graph = Graph()
let screen = graph.makeSubgraph()                      // owns what is created inside it

let price = graph.withCurrent(screen) { Attribute(value: 10) }
let quantity = graph.withCurrent(screen) { Attribute(value: 3) }
let total = graph.withCurrent(screen) { Attribute(Total(price: price, quantity: quantity)) }

graph.value(of: total)             // 30, computed now
graph.setValue(4, for: quantity)   // total is marked out of date, not recomputed
graph.value(of: total)             // 40, computed now

// A rule can also be a closure:
let doubled = graph.withCurrent(screen) { graph.makeRule { graph.value(of: total) * 2 } }

screen.invalidate()                // frees price, quantity, total and doubled
graph.nodeCount                    // 0
```

What you can build on top of that:

| | |
|---|---|
| `Rule` | A value computed from other attributes. |
| `StatefulRule` | A rule that keeps state between runs and can tell which of its inputs changed. |
| `ResumableRule` | A rule that asks for an input that is not ready and is resumed later, so deep chains do not use the stack (see below). |
| `IndirectAttribute` | An attribute that stands for another one, and can be pointed at a different source. |
| Offset attributes | A field of a struct attribute (`attribute[keyPath: \.field]`) that depends only on that field. |
| `Rule.cachedValue(...)` | A value computed once per equal rule in a subgraph and shared. |
| `Subgraph` | Owner of attributes: nesting, flags, `forEach`, observers, invalidation. |
| `cancelUpdate()` and deadlines | An update that stops early and is finished on the next read. |
| `Graph(shared:)` and contexts | Several contexts over one graph, with the same dependencies and each with its own flags and update callbacks. |

A graph is used from **one thread**. Different graphs can be used from different threads.

## Recursion and stack depth

The engine does not use recursion to walk the graph. Marking things out of date, invalidating a subtree, freeing what a subgraph owns, breadth-first search and the update of dependencies that are already known all use explicit stacks and queues, and are tested with chains of 20,000 to 100,000 levels.

There is one place where the native stack is used, and it is the same one Apple's framework has: **a rule whose body reads an attribute that is out of date or has never been computed** runs the update of that attribute from inside the body. A chain of rules that is read for the first time, each level reading the next from inside its body, therefore nests once per level.

- The engine checks how much stack is left before each nested update. If less than 64 KB is left, it stops with the message `a closure rule read a dirty input too deep for the native stack: use makeResumableRule for deep chains`, instead of overflowing the stack.
- **`ResumableRule`s do not nest.** A rule that asks for an input that is not ready returns and is resumed when the input is, so a chain of 100,000 resumable rules is evaluated for the first time with an empty frame stack. A chain of ordinary rules that has been computed once (warm) is also updated without nesting.
- The practical rule: use ordinary rules, and use `makeResumableRule` for the rules at the base of a chain that can be very deep and is read cold.

## Compatibility with Apple's AttributeGraph

The public API uses the names and signatures of the native Swift interface (`Attribute`, `Rule`, `Subgraph`, `Graph`, `IndirectAttribute`, ...). The behaviour is compared with macOS 15.8.3 on Apple Silicon by running the same scenarios, and a random-sequence fuzzer, on both sides and comparing the results.

**[COVERAGE.md](COVERAGE.md)** has, per area, what was compared, what is the same, and the differences that are known and accepted. Parity is stated per behaviour, not for the framework as a whole: read it before relying on a particular API behaving like Apple's. A few things are on purpose different or not covered (debug tracing, profiling and the tree recording; reading an attribute whose subgraph was freed, which is undefined in the native framework).

## Performance

The latest native comparison was measured on **2026-12-01** on macOS 15.8.3 (`24H241`), Apple Silicon, at `master` commit `460d91e`. It used the same Release (`-O`) workloads for both engines, with one warm-up and an interleaved median of five runs per workload. The engine was faster in **19 of 24 comparable cases**, especially on larger graphs:

| Workload | Size | Native | SwiftAttributeGraph | Result |
|---|---:|---:|---:|---:|
| `create-inputs-rules` | 100,000 | 619.61 ms | 32.47 ms | 19.08× faster |
| `hot-chain` | 100,000 | 531.90 ms | 64.08 ms | 8.30× faster |
| `fan-in` | 100,000 | 1,418.04 ms | 29.44 ms | 48.17× faster |
| `cold-read-moderate` | 5,000 | 93.46 ms | 2.67 ms | 35.01× faster |
| `diamond-layers` | 10,000 | 6.20 ms | 7.35 ms | Native was 1.19× faster |

Small workloads are mixed: process startup is a significant part of cases below 1 ms, and the native engine won some of them. Two workloads were not comparable or did not finish natively: `subgraph-churn` used a faulty native benchmark adapter that created nodes in the root subgraph instead of the temporary subgraph, and `display-list-shape` at 100,000 timed out after 60 seconds. Those results are excluded from the comparison; `subgraph-churn` needs a corrected adapter and a new run.

The latest standalone Release `StressBenchmark` run passed its budgets and reported no retained-memory growth (`52.2 MB` before and after). It measured 10,000-subgraph creation at 8.26 ms, release at 13.66 ms, and a 100,000-rule chain at 35.449 ms. This was a single run, so treat these as a health check rather than a statistical comparison. Benchmark results are workload- and machine-specific; they are not a blanket performance guarantee.

## Requirements, build and tests

Swift 6 toolchain, macOS 13 or later (see `Package.swift`). The Windows code (thread-local storage and locks through `WinSDK`) is written but has not been run: everything described here was checked on macOS arm64.

```bash
swift build
swift test                                                       # the whole suite (debug)
swift test -c release -Xswiftc -enable-testing --filter Depth    # the stack-depth contract in release
```

The comparison with Apple's framework needs a Mac and a probe that links its private framework, so it is a development tool and is not part of this package. Its method and results are in [COVERAGE.md](COVERAGE.md).

## Part of an SDK

`SwiftAttributeGraph` is the lowest layer of a declarative UI SDK:

1. **SwiftAttributeGraph** (this package): the reactive computation graph.
2. **SwiftUICore**: the declarative types (`View`, `State`, `Binding`, `Environment`, `Layout`).
3. **SwiftUI**: controls, scenes and the windowing backends.

## License

Licensed under the [Apache License, Version 2.0](LICENSE). Copyright 2026 Jonathan Stasky and the SwiftAttributeGraph project authors.

You may use, modify and redistribute this software, including in commercial products, provided that you keep the copyright notices and the [NOTICE](NOTICE) file, state the changes you made to modified files, and include a copy of the license. Contributions are welcome under the same license with a `Signed-off-by` line; see [CONTRIBUTING.md](CONTRIBUTING.md).

This project is independent of Apple Inc. Apple, macOS, Swift, SwiftUI and AttributeGraph are trademarks of Apple Inc.
