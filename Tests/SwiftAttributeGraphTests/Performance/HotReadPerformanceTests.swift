import Testing
@testable import SwiftAttributeGraph

/// Baseline for the hot read path before the shared-graph split (`docs/DISENO-GRAFO-COMPARTIDO.md` §5, phase 1). Run in
/// release, several times:
///
///     swift test -c release -Xswiftc -enable-testing --filter HotReadPerformance
///
/// Creation is outside the timed part: only warm reads are measured.
///
/// Gate: release only, 10 million warm reads, median of 15 runs. Measured on macOS 15.8.3 (build 24H241),
/// Apple Silicon: about 145 ms per test (141 to 146 ms over four runs, roughly 14.1 to 14.6 ns per read).
/// The limit is that baseline plus 5 %. If the machine changes, measure again and update the baseline
/// here; do not relax the limit without a measurement.
@Suite(.serialized) struct HotReadPerformanceTests {
    /// Baseline in milliseconds for 10 million warm reads on the reference machine (see the suite comment).
    private static let baselineMilliseconds = 145.0
    private static let limitMilliseconds = baselineMilliseconds * 1.05
    private static func median(runs: Int = 15, _ body: () -> Void) -> Double {
        var samples: [Double] = []
        let clock = ContinuousClock()
        for _ in 0..<runs {
            let elapsed = clock.measure(body)
            samples.append(Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    @Test func tenMillionWarmInputReads() {
        let graph = Graph()
        let inputs = (0..<1_000).map { graph.makeInput($0) }
        var checksum = 0
        let ms = Self.median {
            for _ in 0..<10_000 { for input in inputs { checksum &+= graph.value(of: input) } }
        }
        print("PERF hot input reads: \(ms) ms for 10M reads (checksum \(checksum & 1))")
        #if !DEBUG
        #expect(ms < Self.limitMilliseconds)
        #endif
    }

    @Test func tenMillionWarmRuleReads() {
        let graph = Graph()
        let source = graph.makeInput(3)
        let rule = graph.makeRule { graph.value(of: source) + 1 }
        _ = graph.value(of: rule)
        var checksum = 0
        let ms = Self.median {
            for _ in 0..<10_000_000 { checksum &+= graph.value(of: rule) }
        }
        print("PERF hot rule reads: \(ms) ms for 10M reads (checksum \(checksum & 1))")
        #if !DEBUG
        #expect(ms < Self.limitMilliseconds)
        #endif
    }
}
