import Testing
@testable import SwiftAttributeGraph

/// `Attribute.changedValue(options:)` (`AGAttribute.changedValue`). Measured on macOS 15.8 (`changed-value`): outside a rule
/// it is always `false`. Inside a rule it reports whether the input changed since the rule's previous run.
@Suite struct AttributeChangedValueTests {
    @Test func outsideARuleItIsAlwaysFalse() {
        let graph = Graph()
        let input = graph.makeInput(1)
        graph.setValue(2, for: input)
        let read = input.changedValue()
        #expect(read.value == 2)
        #expect(read.changed == false)
    }

    @Test func insideARuleItReportsAChangeSinceThePreviousRun() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var seen: [Bool] = []
        let rule = graph.makeRule { () -> Int in
            let read = source.changedValue()
            seen.append(read.changed)
            return read.value
        }
        _ = graph.value(of: rule)
        graph.setValue(2, for: source)
        _ = graph.value(of: rule)
        rule.invalidateValue()
        _ = graph.value(of: rule)
        #expect(seen == [true, true, false])
    }

    @Test func outsideARuleADirtyRuleReportsWhetherItsValueChanged() {
        let graph = Graph()
        let source = graph.makeInput(5)
        let rule = graph.makeRule { source.value * 2 }
        let first = rule.changedValue()
        #expect(first.value == 10)
        #expect(first.changed == true)

        let clean = rule.changedValue()
        #expect(clean.value == 10)
        #expect(clean.changed == false)

        graph.setValue(7, for: source)
        let afterChange = rule.changedValue()
        #expect(afterChange.value == 14)
        #expect(afterChange.changed == true)

        let constant = graph.makeRule { () -> Int in
            _ = source.value
            return 99
        }
        #expect(constant.changedValue() == (99, true))
        graph.setValue(8, for: source)
        let sameValue = constant.changedValue()
        #expect(sameValue.value == 99)
        #expect(sameValue.changed == false)
    }

    @Test func option4InsideARuleDoesNotRecordDependencyAndMatchesValueRef() {
        let graph = Graph()
        let input = graph.makeInput(5)
        let dirtyChanging = graph.makeRule { input.value * 2 }
        let dirtyUnchanging = graph.makeRule { () -> Int in
            _ = input.value
            return 99
        }
        _ = graph.value(of: dirtyUnchanging)
        graph.setValue(6, for: input)

        var outerRuns = 0
        var inputChanged: [Bool] = []
        var changingFlags: [Bool] = []
        var unchangingFlags: [Bool] = []
        let outer = graph.makeRule { () -> Int in
            outerRuns += 1
            let pIn1 = input.changedValue(options: .incrementGraphVersion)
            let pIn2 = input.changedValue(options: .incrementGraphVersion)
            inputChanged.append(contentsOf: [pIn1.changed, pIn2.changed])

            let pCh1 = dirtyChanging.changedValue(options: .incrementGraphVersion)
            let pCh2 = dirtyChanging.changedValue(options: .incrementGraphVersion)
            changingFlags.append(contentsOf: [pCh1.changed, pCh2.changed])

            let pUn1 = dirtyUnchanging.changedValue(options: .incrementGraphVersion)
            let pUn2 = dirtyUnchanging.changedValue(options: .incrementGraphVersion)
            unchangingFlags.append(contentsOf: [pUn1.changed, pUn2.changed])

            return pIn1.value + pCh1.value + pUn1.value
        }

        #expect(graph.value(of: outer) == 6 + 12 + 99)
        #expect(inputChanged == [false, false])
        #expect(changingFlags == [true, false])
        #expect(unchangingFlags == [false, false])

        // Option 4 must not create a dependency edge on outer.
        graph.setValue(10, for: input)
        #expect(graph.value(of: outer) == 6 + 12 + 99)
        #expect(outerRuns == 1)
    }

    @Test func option4IgnoresPriorEdgeInTheSameRuleRun() {
        let graph = Graph()
        let input = graph.makeInput(5)
        var tracked = false
        var untracked = true
        let rule = graph.makeRule { () -> Int in
            tracked = input.changedValue(options: []).changed
            untracked = input.changedValue(options: .incrementGraphVersion).changed
            return input.value
        }
        #expect(graph.value(of: rule) == 5)
        #expect(tracked == true)
        #expect(untracked == false)
    }
}
