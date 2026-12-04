import Testing
@testable import SwiftAttributeGraph

/// Tests for M8: tools — counters, graph dump, memory footprint.
@Suite struct IntrospectionTests {

    // MARK: - Edge counters

    @Test func inputAndOutputCountOfAnAttribute() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let b = graph.makeInput(2)
        let rule = graph.makeRule { a.value + b.value }
        _ = graph.value(of: rule)

        #expect(graph.inputCount(of: rule.id) == 2)
        #expect(graph.outputCount(of: a.id) == 1)
        #expect(graph.outputCount(of: b.id) == 1)
    }

    @Test func edgeCountIsTheSumOfAllInputEdges() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let b = graph.makeInput(2)
        let c = graph.makeRule { a.value + b.value }
        let d = graph.makeRule { c.value + 1 }
        _ = graph.value(of: c)
        _ = graph.value(of: d)

        // c reads a and b (2 edges), d reads c (1 edge): 3 total.
        #expect(graph.edgeCount == 3)
    }

    @Test func edgeCountUpdatesAfterPruning() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let flag = graph.makeInput(true)

        let rule = graph.makeRule {
            _ = flag.value
            return flag.value ? a.value + 1 : 0
        }
        _ = graph.value(of: rule)
        #expect(graph.edgeCount == 2) // reads flag and a

        graph.setValue(false, for: flag)
        _ = graph.value(of: rule) // prunes the edge to a
        #expect(graph.edgeCount == 1) // only flag remains
    }

    // MARK: - Recalculation counter

    @Test func recalculationCountIncrementsWhenARuleRuns() {
        let graph = Graph()
        let input = graph.makeInput(0)
        let rule = graph.makeRule { input.value + 1 }

        #expect(graph.recalculationCount == 0)

        _ = graph.value(of: rule)
        #expect(graph.recalculationCount == 1)

        // Reading again without changes: the rule is cut, not re-run.
        _ = graph.value(of: rule)
        #expect(graph.recalculationCount == 1)

        // Changing the input forces a re-run.
        graph.setValue(1, for: input)
        _ = graph.value(of: rule)
        #expect(graph.recalculationCount == 2)
    }

    @Test func recalculationCountCountsEachIndependentRun() {
        let graph = Graph()
        let input = graph.makeInput(0)
        let rules = (0..<5).map { _ in graph.makeRule { input.value + 1 } }
        for rule in rules { _ = graph.value(of: rule) }

        #expect(graph.recalculationCount == 5)
    }

    // MARK: - Graph dump

    @Test func dumpListsLiveAttributes() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let rule = graph.makeRule { a.value + 1 }
        _ = graph.value(of: rule)

        let dump = graph.dump()
        #expect(dump.contains("attributes"))
        #expect(dump.contains("edges"))
        #expect(dump.contains(String(a.id.index)))
        #expect(dump.contains(String(rule.id.index)))
    }

    @Test func dumpShowsInputAndRuleDifferently() {
        let graph = Graph()
        let input = graph.makeInput(5)
        let rule = graph.makeRule { input.value * 2 }
        _ = graph.value(of: rule)

        let dump = graph.dump()
        // The input line should say "input", the rule line should say "rule".
        let inputLine = dump.split(separator: "\n").first { $0.contains("gen=") && $0.contains("input") }
        let ruleLine = dump.split(separator: "\n").first { $0.contains("gen=") && $0.contains("rule") }
        #expect(inputLine != nil)
        #expect(ruleLine != nil)
    }

    // MARK: - Memory footprint

    @Test func updateFrameAndInputEdgeFitCompactCacheLineStrides() {
        #expect(MemoryLayout<UpdateFrame>.stride == 16)
        #expect(MemoryLayout<InputEdge>.stride == 16)
    }

    @Test func estimatedMemoryFootprintIsPositiveAndGrows() {
        let graph = Graph()
        let first = graph.estimatedMemoryFootprint
        #expect(first > 0)

        _ = (0..<100).map { graph.makeInput($0) }
        let after = graph.estimatedMemoryFootprint
        #expect(after > first)
    }

    @Test func estimatedMemoryFootprintReflectsEdges() {
        let graph = Graph()
        let base = graph.estimatedMemoryFootprint

        let input = graph.makeInput(0)
        let rules = (0..<10).map { _ in graph.makeRule { input.value + 1 } }
        for rule in rules { _ = graph.value(of: rule) }

        let withEdges = graph.estimatedMemoryFootprint
        #expect(withEdges > base)
    }

    // MARK: - C31: breadthFirstSearch

    @Test func breadthFirstSearchVisitsStartThenNeighboursInOrderAndStopsOnMatch() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let b = graph.makeInput(2)
        let r1 = graph.makeRule { a.value + b.value }
        let r2 = graph.makeRule { r1.value + a.value }
        _ = graph.value(of: r2)

        // Search inputs from `r2`: visits `r2`, then its inputs in ascending ID order (`a`, `r1`), then `b`.
        var visitedInputs: [AttributeID] = []
        let foundAllInputs = graph.breadthFirstSearch(from: r2, options: .searchInputs) { attr in
            visitedInputs.append(attr.id)
            return false
        }
        #expect(!foundAllInputs)
        #expect(visitedInputs == [r2.id, a.id, r1.id, b.id])

        // Search outputs from `a`: visits `a`, then `r1`, `r2`.
        var visitedOutputs: [AttributeID] = []
        let foundAllOutputs = graph.breadthFirstSearch(from: a, options: .searchOutputs) { attr in
            visitedOutputs.append(attr.id)
            return false
        }
        #expect(!foundAllOutputs)
        #expect(visitedOutputs == [a.id, r1.id, r2.id])

        // Early exit when predicate returns `true`.
        var visitedStop: [AttributeID] = []
        let stopped = graph.breadthFirstSearch(from: r2, options: .searchInputs) { attr in
            visitedStop.append(attr.id)
            return attr.id == r1.id
        }
        #expect(stopped)
        #expect(visitedStop == [r2.id, a.id, r1.id])

        // Empty options visit only the start node.
        var visitedEmpty: [AttributeID] = []
        let foundEmpty = graph.breadthFirstSearch(from: r2, options: []) { attr in
            visitedEmpty.append(attr.id)
            return false
        }
        #expect(!foundEmpty)
        #expect(visitedEmpty == [r2.id])

        // Attribute handle breadthFirstSearch matches graph method
        var handleVisited: [AttributeID] = []
        r2.breadthFirstSearch(options: .searchInputs) { attr in
            handleVisited.append(attr.id)
            return false
        }
        #expect(handleVisited == visitedInputs)
    }

    @Test func breadthFirstSearchResolvesAndSkipsIndirectAndOffsetAttributes() {
        struct Pair: Equatable {
            var first: Int
            var second: Int
        }

        let graph = Graph()
        let a = graph.makeInput(10)
        let r1 = graph.makeRule { a.value + 1 }
        let ind = IndirectAttribute(source: r1)
        let r2 = graph.makeRule { ind.value * 2 }
        _ = graph.value(of: r2)

        // Inputs from `r2` traverse through `ind` without delivering `ind` to the callback.
        var fromR2In: [AttributeID] = []
        let foundR2In = graph.breadthFirstSearch(from: r2, options: .searchInputs) { attr in
            fromR2In.append(attr.id)
            return false
        }
        #expect(!foundR2In)
        #expect(fromR2In == [r2.id, r1.id, a.id])

        // Outputs from `a` traverse through `ind` to `r2`, without delivering `ind` to the callback.
        var fromAOut: [AttributeID] = []
        let foundAOut = graph.breadthFirstSearch(from: a, options: .searchOutputs) { attr in
            fromAOut.append(attr.id)
            return false
        }
        #expect(!foundAOut)
        #expect(fromAOut == [a.id, r1.id, r2.id])

        // Starting from `ind` resolves to `r1` before visiting.
        var fromIndIn: [AttributeID] = []
        let foundIndIn = graph.breadthFirstSearch(from: ind.attribute, options: .searchInputs) { attr in
            fromIndIn.append(attr.id)
            return false
        }
        #expect(!foundIndIn)
        #expect(fromIndIn == [r1.id, a.id])

        // Offset attribute: starting from offset, inputs through offset, and outputs through offset.
        let p = graph.makeInput(Pair(first: 7, second: 9))
        let off = graph.withCurrent(graph.rootSubgraph) { p.unsafeOffset(at: 0, as: Int.self) }
        let r = graph.makeRule { off.value + 3 }
        _ = graph.value(of: r)

        var fromRIn: [AttributeID] = []
        graph.breadthFirstSearch(from: r, options: .searchInputs) { attr in
            fromRIn.append(attr.id)
            return false
        }
        #expect(fromRIn == [r.id, p.id])

        var fromPOut: [AttributeID] = []
        graph.breadthFirstSearch(from: p, options: .searchOutputs) { attr in
            fromPOut.append(attr.id)
            return false
        }
        #expect(fromPOut == [p.id, r.id])

        var fromOffIn: [AttributeID] = []
        graph.breadthFirstSearch(from: off, options: .searchInputs) { attr in
            fromOffIn.append(attr.id)
            return false
        }
        #expect(fromOffIn == [p.id])

        // Starting from an indirect whose resolved source is dead returns false without invoking body.
        let sub = Subgraph(graph: graph)
        let deadSource = sub.apply { graph.makeInput(1) }
        let deadInd = IndirectAttribute(source: deadSource)
        sub.invalidate()
        deadInd.resetSource()
        var visitedDead: [AttributeID] = []
        let foundDead = graph.breadthFirstSearch(from: deadInd.attribute, options: .searchInputs) { attr in
            visitedDead.append(attr.id)
            return false
        }
        #expect(!foundDead)
        #expect(visitedDead.isEmpty)
    }

    @Test func breadthFirstSearchRespectsGraphContextBoundaryUnlessTraverseGraphContextsSet() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)

        let a1 = g1.makeInput(42)
        let r2 = g2.makeRule { a1.value + 1 }
        _ = g2.value(of: r2)

        // Default (without .traverseGraphContexts): stops at GraphContext boundary.
        var inNoCross: [AttributeID] = []
        g2.breadthFirstSearch(from: r2, options: .searchInputs) { attr in
            inNoCross.append(attr.id)
            return false
        }
        #expect(inNoCross == [r2.id])

        var outNoCross: [AttributeID] = []
        g1.breadthFirstSearch(from: a1, options: .searchOutputs) { attr in
            outNoCross.append(attr.id)
            return false
        }
        #expect(outNoCross == [a1.id])

        // With .traverseGraphContexts: crosses GraphContext boundary in both directions.
        var inCross: [AttributeID] = []
        g2.breadthFirstSearch(from: r2, options: [.searchInputs, .traverseGraphContexts]) { attr in
            inCross.append(attr.id)
            return false
        }
        #expect(inCross == [r2.id, a1.id])

        var outCross: [AttributeID] = []
        g1.breadthFirstSearch(from: a1, options: [.searchOutputs, .traverseGraphContexts]) { attr in
            outCross.append(attr.id)
            return false
        }
        #expect(outCross == [a1.id, r2.id])
    }
}
