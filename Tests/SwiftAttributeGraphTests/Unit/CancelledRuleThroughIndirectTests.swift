import Testing
@testable import SwiftAttributeGraph

/// A rule `r` (reads input `a`, returns `a * 2`) cancels the update, and is read through an indirect attribute. Every row of
/// `expected` was measured natively with the probe `cancelind` (macOS 15.8.3, Debug and Release identical): the value read, the
/// evaluations of `r` and of a consumer `c` of the indirect, and the `valueState` of `r`, of the indirect and of `c`.
///
/// Native `_AGGraphCancelUpdate` (`0x1b1a6e668`) -> `UpdateStack::cancel` (`0x1b1a4ed88`) marks every frame of the running update
/// stack (and of its parent stacks) as cancelled; a cancelled node stays dirty with no pending bit (`valueState` 9 once it has a value) and
/// the next read evaluates it again. Reading it through an indirect or a chain of indirects changes none of that.
@Suite struct CancelledRuleThroughIndirectTests {
    struct Row: Equatable, CustomStringConvertible {
        let label: String
        let v: Int64?
        let evals: Int
        let consumerEvals: Int
        let vsR: UInt8
        let vsI: UInt8
        let vsC: UInt8
        init(_ label: String, v: Int64?, evals: Int, consumerEvals: Int, vsR: UInt8, vsI: UInt8, vsC: UInt8) {
            self.label = label; self.v = v; self.evals = evals; self.consumerEvals = consumerEvals
            self.vsR = vsR; self.vsI = vsI; self.vsC = vsC
        }
        var description: String { "\(label)|v=\(v.map(String.init) ?? "-")|evals=\(evals)|cE=\(consumerEvals)|vsR=\(vsR)|vsI=\(vsI)|vsC=\(vsC)" }
    }

    static let expected: [String: [Row]] = [
        "direct": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("1-read1", v: 999, evals: 1, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("2-read2", v: 20, evals: 2, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("3-read3", v: 20, evals: 2, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("4-write50", v: nil, evals: 2, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("5-read", v: 100, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("6-read", v: 120, evals: 4, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
        ],
        "indirect": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("1-read1", v: 999, evals: 1, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("2-read2", v: 20, evals: 2, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("3-read3", v: 20, evals: 2, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("4-write50", v: nil, evals: 2, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("5-read", v: 100, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("6-read", v: 120, evals: 4, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
        ],
        "indirect-twice": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("1-read1", v: 999, evals: 1, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("2-read2", v: 999, evals: 2, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("3-read3", v: 20, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("4-write50", v: nil, evals: 3, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("5-read", v: 100, evals: 4, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("6-read", v: 120, evals: 5, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
        ],
        "consumer": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("1-read1", v: 1000, evals: 1, consumerEvals: 1, vsR: 9, vsI: 9, vsC: 9),
            Row("2-read2", v: 21, evals: 2, consumerEvals: 2, vsR: 8, vsI: 8, vsC: 8),
            Row("3-read3", v: 21, evals: 2, consumerEvals: 2, vsR: 8, vsI: 8, vsC: 8),
            Row("4-write50", v: nil, evals: 2, consumerEvals: 2, vsR: 9, vsI: 9, vsC: 9),
            Row("5-read", v: 101, evals: 3, consumerEvals: 3, vsR: 8, vsI: 8, vsC: 8),
            Row("6-read", v: 121, evals: 4, consumerEvals: 4, vsR: 8, vsI: 8, vsC: 8),
        ],
        "reeval-indirect": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("0b-warm", v: 20, evals: 1, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("0c-write50", v: nil, evals: 1, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("1-read1", v: 999, evals: 2, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("2-read2", v: 100, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("3-read3", v: 100, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("4-write50", v: nil, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("5-read", v: 100, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("6-read", v: 120, evals: 4, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
        ],
        "chain": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("1-read1", v: 999, evals: 1, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("2-read2", v: 20, evals: 2, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("3-read3", v: 20, evals: 2, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("4-write50", v: nil, evals: 2, consumerEvals: 0, vsR: 9, vsI: 9, vsC: 3),
            Row("5-read", v: 100, evals: 3, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
            Row("6-read", v: 120, evals: 4, consumerEvals: 0, vsR: 8, vsI: 8, vsC: 3),
        ],
        "cc-indirect": [
            Row("0-created", v: nil, evals: 0, consumerEvals: 0, vsR: 3, vsI: 3, vsC: 3),
            Row("1-read1", v: 5555, evals: 1, consumerEvals: 1, vsR: 8, vsI: 8, vsC: 9),
            Row("2-read2", v: 21, evals: 1, consumerEvals: 2, vsR: 8, vsI: 8, vsC: 8),
            Row("3-read3", v: 21, evals: 1, consumerEvals: 2, vsR: 8, vsI: 8, vsC: 8),
            Row("4-write50", v: nil, evals: 1, consumerEvals: 2, vsR: 9, vsI: 9, vsC: 9),
            Row("5-read", v: 101, evals: 2, consumerEvals: 3, vsR: 8, vsI: 8, vsC: 8),
            Row("6-read", v: 121, evals: 3, consumerEvals: 4, vsR: 8, vsI: 8, vsC: 8),
        ],
    ]

    /// Mirrors the native probe `cancelind <variant>`.
    func trace(_ variant: String) -> [Row] {
        let graph = Graph()
        let a = graph.makeInput(Int64(10))
        var evals = 0
        let reeval = variant.contains("reeval"), chain = variant.contains("chain"), consumerCancels = variant.contains("cc")
        var cancelsLeft = (reeval || consumerCancels) ? 0 : (variant.hasSuffix("twice") ? 2 : 1)
        var consumerCancelsLeft = consumerCancels ? 1 : 0
        let r = graph.makeRule { () -> Int64 in
            evals += 1
            let v = a.value * 2
            if cancelsLeft > 0 { cancelsLeft -= 1; graph.cancelUpdate(); return 999 }
            return v
        }
        let size = MemoryLayout<Int64>.size
        let ia1 = r.createIndirect(size: size)
        let ia = chain ? ia1.createIndirect(size: size) : ia1
        var consumerEvals = 0
        let c = graph.makeRule { () -> Int64 in
            consumerEvals += 1
            let v = ia.value + 1
            if consumerCancelsLeft > 0 { consumerCancelsLeft -= 1; graph.cancelUpdate(); return 5555 }
            return v
        }
        let target: Attribute<Int64>
        if variant.hasPrefix("direct") { target = r } else if variant.hasPrefix("consumer") || consumerCancels { target = c } else { target = ia }
        var rows: [Row] = []
        func state(_ label: String, _ v: Int64?) {
            rows.append(Row(label, v: v, evals: evals, consumerEvals: consumerEvals, vsR: r.valueState.rawValue & 0x0B,
                            vsI: ia.valueState.rawValue & 0x0B, vsC: c.valueState.rawValue & 0x0B))
        }
        state("0-created", nil)
        if reeval {
            state("0b-warm", target.value)
            cancelsLeft = 1
            a.setValue(50); state("0c-write50", nil)
        }
        state("1-read1", target.value)
        state("2-read2", target.value)
        state("3-read3", target.value)
        a.setValue(50); state("4-write50", nil)
        state("5-read", target.value)
        a.setValue(60)
        state("6-read", target.value)
        return rows
    }

    @Test(arguments: ["direct", "indirect", "indirect-twice", "consumer", "reeval-indirect", "chain", "cc-indirect"])
    func cancelledRuleReadThroughIndirectsMatchesNativeTrace(variant: String) {
        #expect(trace(variant) == Self.expected[variant])
    }
}
