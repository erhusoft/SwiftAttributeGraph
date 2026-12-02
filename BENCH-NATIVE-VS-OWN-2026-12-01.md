# AttributeGraph Native vs. SwiftAttributeGraph Benchmarks (2026-12-01)

## Scope and method

- **Engine revision:** `master`, `460d91e118c46c645bf77587f0179aedb90bf3c5`.
- **Native runtime:** AttributeGraph.framework 7.0.80, macOS 15.8.3 (`24H241`), arm64.
- **Toolchain:** Apple Swift 6.2.4.
- **Configuration:** Release (`-O`), same benchmark source and workload parameters for both engines; one warm-up followed by an interleaved median of five measurements per case; 60-second timeout.
- **Interpretation:** `Native / Own > 1.0x` means SwiftAttributeGraph was faster. Ratios below `1.0x` mean the native engine was faster.

The measurements came from `tools/NativeProbe/Bench/bench.py`. Results are specific to these workloads and this machine; they are not a general performance guarantee.

## Native vs. own engine

| Workload | Size | Native median (range) | SwiftAttributeGraph median (range) | Native / Own | Faster |
|---|---:|---:|---:|---:|---|
| `create-inputs-rules` | 1,000 | 0.46 ms (0.41–0.53) | 0.49 ms (0.44–0.60) | 0.92x | Native |
| `create-inputs-rules` | 10,000 | 8.21 ms (8.14–8.88) | 3.15 ms (2.98–3.26) | 2.61x | Own |
| `create-inputs-rules` | 100,000 | 619.61 ms (575.04–652.87) | 32.47 ms (31.55–35.69) | 19.08x | Own |
| `hot-chain` | 1,000 | 3.55 ms (3.45–3.72) | 0.83 ms (0.81–0.90) | 4.29x | Own |
| `hot-chain` | 10,000 | 36.54 ms (36.39–37.76) | 6.57 ms (6.49–6.58) | 5.56x | Own |
| `hot-chain` | 100,000 | 531.90 ms (530.08–534.85) | 64.08 ms (63.74–66.73) | 8.30x | Own |
| `fan-out` | 1,000 | 0.46 ms (0.41–0.47) | 0.68 ms (0.62–0.76) | 0.67x | Native |
| `fan-out` | 10,000 | 6.78 ms (6.76–6.85) | 5.10 ms (5.04–5.12) | 1.33x | Own |
| `fan-out` | 100,000 | 389.65 ms (389.12–391.43) | 52.18 ms (51.24–52.76) | 7.47x | Own |
| `fan-in` | 1,000 | 0.49 ms (0.46–0.51) | 0.37 ms (0.36–0.40) | 1.33x | Own |
| `fan-in` | 10,000 | 17.13 ms (16.98–17.53) | 2.81 ms (2.71–2.85) | 6.10x | Own |
| `fan-in` | 100,000 | 1,418.04 ms (1,417.50–1,421.11) | 29.44 ms (28.92–29.59) | 48.17x | Own |
| `diamond-layers` | 1,000 | 0.51 ms (0.50–0.56) | 0.85 ms (0.83–0.87) | 0.60x | Native |
| `diamond-layers` | 10,000 | 6.20 ms (6.10–6.25) | 7.35 ms (7.12–7.44) | 0.84x | Native |
| `diamond-layers` | 100,000 | 231.58 ms (231.04–232.41) | 73.41 ms (72.90–73.55) | 3.15x | Own |
| `batch-writes` | 1,000 | 102.29 ms (101.94–102.58) | 100.76 ms (100.31–101.11) | 1.02x | Own |
| `batch-writes` | 10,000 | 1,273.01 ms (1,269.79–1,314.61) | 955.00 ms (951.56–959.38) | 1.33x | Own |
| `equal-write-cut` | 1,000 | 0.38 ms (0.37–0.42) | 0.50 ms (0.49–0.61) | 0.76x | Native |
| `equal-write-cut` | 10,000 | 6.38 ms (6.35–6.48) | 3.98 ms (3.93–4.06) | 1.60x | Own |
| `equal-write-cut` | 100,000 | 386.10 ms (383.29–387.04) | 40.86 ms (40.37–41.00) | 9.45x | Own |
| `subgraph-churn`\* | 1,000 | 2.64 ms (2.43–3.08) | 2.57 ms (2.24–3.10) | 1.03x | Own |
| `subgraph-churn`\* | 10,000 | 22.91 ms (22.33–23.02) | 21.77 ms (21.74–22.16) | 1.05x | Own |
| `subgraph-churn`\* | 100,000 | 220.07 ms (213.14–288.39) | 201.32 ms (199.43–206.97) | 1.09x | Own |
| `display-list-shape` | 1,000 | 8.21 ms (8.00–8.42) | 4.68 ms (4.55–4.96) | 1.76x | Own |
| `display-list-shape` | 10,000 | 1,000.05 ms (996.76–1,003.09) | 46.06 ms (44.76–46.84) | 21.71x | Own |
| `cold-read-moderate` | 1,000 | 1.75 ms (1.67–1.81) | 0.62 ms (0.61–0.65) | 2.84x | Own |
| `cold-read-moderate` | 5,000 | 93.46 ms (89.70–133.92) | 2.67 ms (2.51–6.87) | 35.01x | Own |

Across the **27 comparable cases**, SwiftAttributeGraph was faster in **22** and the native engine in **5**. The native wins were four small, sub-millisecond cases and `diamond-layers` at 10,000. Startup and process overhead are significant in the smallest cases.

\* `subgraph-churn` was measured after fixing the native benchmark adapter in `tools/NativeProbe/Bench/Sources/main.swift` (on `master` `10c9fc4`), so both drivers create each iteration's 3 attributes inside the temporary subgraph and verify equivalent pre/post counts (`liveNodes` delta `0`, `createdNodes` delta `3 × N`, `liveSubgraphs` delta `0`, `createdSubgraphs` delta `N`, `runs == N`). Raw results: `tools/NativeProbe/Results/bench-2026-12-01-subgraph-churn-fix/results.json`.

## Excluded cases

`display-list-shape` at 100,000 has no comparison: the native process exceeded the 60-second timeout. SwiftAttributeGraph completed that case in 513.94 ms, but the own-only time is not a ratio.

## Standalone StressBenchmark

A single Release run of the own-engine `StressBenchmark` passed all eight budgets and reported memory at 52.2 MB both before and after. Selected measurements:

| Case | SwiftAttributeGraph |
|---|---:|
| Mount 10,000 components | 9.72 ms |
| Create 10,000 subgraphs | 8.26 ms |
| Release 10,000 subgraphs | 13.66 ms |
| 60-frame average / p99 latency | 0.187 / 0.270 ms |
| 100,000-rule chain | 35.449 ms |

This was one run, unlike the five-run native comparison above. Treat it as a health check, not as a statistical performance comparison.
