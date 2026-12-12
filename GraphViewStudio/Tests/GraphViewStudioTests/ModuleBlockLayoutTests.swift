import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class ModuleBlockLayoutTests: XCTestCase {
    private let cell = NSSize(width: 338, height: 158)

    private func items(_ counts: [String: Int]) -> [ModuleBlockLayout.Item] {
        counts.keys.sorted().flatMap { module in (0..<counts[module]!).map { .init(id: "\(module)\($0)", module: module) } }
    }

    func testEachModuleIsACompactBlockAndBlocksDoNotOverlap() {
        let layout = ModuleBlockLayout.layout(items(["Big": 400, "Mid": 60, "Small": 5]), links: [], cell: cell)
        XCTAssertEqual(layout.positions.count, 465)
        XCTAssertEqual(Set(layout.blocks.keys), ["Big", "Mid", "Small"])
        // A block of 400 nodes is roughly square, not one 63,000-point column.
        let big = try! XCTUnwrap(layout.blocks["Big"])
        XCTAssertLessThan(max(big.width, big.height) / min(big.width, big.height), 2.5)
        XCTAssertLessThan(big.height, 400 * cell.height / 5)
        // Every node sits inside its module's block, and blocks are apart.
        for (id, point) in layout.positions {
            let module = String(id.prefix { $0.isLetter })
            XCTAssertTrue(layout.blocks[module]!.insetBy(dx: -1, dy: -1).contains(point), id)
        }
        let blocks = Array(layout.blocks.values)
        for i in blocks.indices {
            for j in blocks.indices where j > i {
                XCTAssertFalse(blocks[i].intersects(blocks[j]))
            }
        }
        // The whole map is not a strip either.
        let all = blocks.dropFirst().reduce(blocks[0]) { $0.union($1) }
        XCTAssertLessThan(max(all.width, all.height) / min(all.width, all.height), 3)
    }

    func testLinkedNodesSitNextToEachOther() {
        // A chain a0 → a5 → a9 inside one module: the walk places them in neighboring cells.
        let nodes = (0..<12).map { ModuleBlockLayout.Item(id: "a\($0)", module: "A") }
        let layout = ModuleBlockLayout.layout(nodes, links: [("a0", "a5"), ("a5", "a9")], cell: cell)
        let a0 = layout.positions["a0"]!, a5 = layout.positions["a5"]!, a9 = layout.positions["a9"]!
        XCTAssertEqual(hypot(a5.x - a0.x, a5.y - a0.y), cell.width, accuracy: 0.5)
        XCTAssertEqual(hypot(a9.x - a5.x, a9.y - a5.y), cell.width, accuracy: 0.5)
    }

    func testLayoutIsDeterministic() {
        let nodes = items(["A": 30, "B": 17, "C": 2])
        let links = [("A1", "A2"), ("B3", "A4"), ("C0", "B1")]
        let first = ModuleBlockLayout.layout(nodes, links: links, cell: cell)
        let second = ModuleBlockLayout.layout(nodes, links: links, cell: cell)
        XCTAssertEqual(first.positions, second.positions)
        XCTAssertEqual(first.blocks, second.blocks)
    }

    func testGeneratedMapsAreLaidOutByModuleBlocks() throws {
        var sources: [String: String] = [:]
        for file in 0..<40 {
            sources["Sources/Pkg/\(file < 30 ? "Large" : "Small")/F\(file).swift"] =
                "func f\(file)() { f\((file + 1) % 40)() }\nfunc g\(file)() {}\nfunc h\(file)() {}\n"
        }
        let map = try ProjectMapGenerator.generate(sources: sources, project: "Blocks")
        let graph = ProjectGraphDisplay(map: map).graph(allNodes: true)
        let large = graph.nodes.filter { $0.moduleName == "Large" }
        XCTAssertGreaterThan(large.count, 100)
        let ys = large.map(\.position.y), xs = large.map(\.position.x)
        let height = ys.max()! - ys.min()!, width = xs.max()! - xs.min()!
        XCTAssertGreaterThan(width, 0, "The module spreads over several columns")
        XCTAssertLessThan(height, CGFloat(large.count) * 158 / 4)
    }

    func testCanvasOutlinesEachVisibleModule() throws {
        let canvas = CallMapCanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        canvas.graphStudioStyle = true
        func node(_ id: String, _ module: String, _ x: CGFloat, _ y: CGFloat) -> CallMapNode {
            CallMapNode(id: id, title: id, subtitle: "Function", layer: .publicAPI, moduleName: module, filePath: "",
                        perfBadge: "", summary: "", position: NSPoint(x: x, y: y), defaultPosition: NSPoint(x: x, y: y))
        }
        canvas.setProjectGraph(nodes: [node("a", "A", 0, 0), node("b", "A", 400, 200), node("c", "B", 1200, 0)],
                               edges: [], modules: ["A", "B"], preservePositions: true)
        let regions = canvas.moduleRegions
        XCTAssertEqual(Set(regions.keys), ["A", "B"])
        let a = try XCTUnwrap(regions["A"])
        XCTAssertTrue(a.contains(NSPoint(x: 1, y: 1)) && a.contains(NSPoint(x: 401, y: 201)))
        XCTAssertFalse(a.intersects(try XCTUnwrap(regions["B"])))
        canvas.setVisibleModules(["B"], refit: false)
        XCTAssertEqual(Set(canvas.moduleRegions.keys), ["B"])
    }

    func testResetKeepsModuleBlocksAndFitShowsTheWholeProject() throws {
        let canvas = CallMapCanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        canvas.graphStudioStyle = true
        let nodes = (0..<600).map { index -> CallMapNode in
            let module = "M\(index % 6)"
            return CallMapNode(id: "n\(index)", title: "n\(index)", subtitle: "Function", layer: .publicAPI, moduleName: module,
                               filePath: "", perfBadge: "", summary: "", position: .zero, defaultPosition: .zero)
        }
        canvas.setProjectGraph(nodes: nodes, edges: [], modules: (0..<6).map { "M\($0)" }, preservePositions: true)
        canvas.resetLayout()
        let regions = canvas.moduleRegions
        XCTAssertEqual(regions.count, 6)
        let all = regions.values.dropFirst().reduce(regions.values.first!) { $0.union($1) }
        XCTAssertLessThan(max(all.width, all.height) / min(all.width, all.height), 3, "Reset gives blocks, not columns")
        // Fit shows every node, even far below the old 22 % floor.
        XCTAssertLessThan(canvas.zoom, 0.22)
        for node in canvas.nodes {
            XCTAssertTrue(canvas.bounds.insetBy(dx: -1, dy: -1).contains(canvas.worldToView(node.position)), node.id)
        }
    }
}
