import AppKit
import XCTest
@testable import GraphViewStudio

/// The Cards view: rows with anchors, links that join rows (`sourcePort` / `targetPort`) and wiring with the mouse.
@MainActor
final class CardPortTests: XCTestCase {
    private let source = """
    struct Counter {
        var value: Int
        func increment(by step: Int) -> Int { value + step }
    }
    func render(count: Int) -> String { "" }
    """

    private func generatedMap() throws -> ProjectMap {
        try ProjectMapGenerator.generate(sources: ["Sources/App/Counter.swift": source], project: "App")
    }

    private func id(_ name: String, in map: ProjectMap) throws -> String {
        try XCTUnwrap(map.nodes.first { $0.name == name }?.id, name)
    }

    // MARK: Edge model

    func testPortsSurviveEveryConversionAndOldFilesStillRead() throws {
        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "M", documentation: "")
        let b = try document.addNode(title: "B", module: "M", documentation: "")
        let out = try document.addPort(to: a, named: "result")
        let into = try document.addPort(to: b, named: "value")
        try document.connect(from: a, to: b, label: nil, sourcePort: out, targetPort: into)
        try document.connect(from: b, to: a, label: "back")
        let map = document.map

        // The neutral document declares the types and drops `editable`; nodes and links come back unchanged.
        let converted = try ProjectMap(document: GraphDocument(map: map))
        XCTAssertEqual(converted.edges, map.edges)
        XCTAssertEqual(converted.nodes, map.nodes)
        let json = try JSONEncoder().encode(map)
        XCTAssertEqual(try JSONDecoder().decode(ProjectMap.self, from: json), map)
        let neutral = try ProjectMap(document: GraphJSON.decode(GraphJSON.encode(GraphDocument(map: map))))
        XCTAssertEqual(neutral.edges, map.edges)
        XCTAssertEqual(neutral.nodes, map.nodes)
        XCTAssertEqual(map.edges.first { $0.label == nil }?.sourcePort, out)

        // A link without ports writes no port keys, so files from before ports read the same.
        let plain = try XCTUnwrap(map.edges.first { $0.label == "back" })
        let plainJSON = try XCTUnwrap(String(data: JSONEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(plainJSON.contains("Port"))
        let old = #"{"from":"x","to":"y","kind":"connection","label":"calls"}"#
        let decoded = try JSONDecoder().decode(ProjectMap.Edge.self, from: Data(old.utf8))
        XCTAssertNil(decoded.sourcePort)
        XCTAssertNil(decoded.targetPort)
    }

    func testOtherViewsGetTheSameNodeToNodeEdges() throws {
        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "M", documentation: "")
        let b = try document.addNode(title: "B", module: "M", documentation: "")
        let port = try document.addPort(to: b, named: "input")
        try document.connect(from: a, to: b, label: nil, targetPort: port)
        let graph = ProjectGraphDisplay(map: document.map).graph(allNodes: true)
        XCTAssertEqual(graph.edges.count, 1)
        XCTAssertEqual(graph.edges[0].from, a)
        XCTAssertEqual(graph.edges[0].to, b)
        XCTAssertEqual(graph.edges[0].targetPort, port)

        let view = ForceGraphView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.animates = false
        view.setGraph(nodes: graph.nodes, edges: graph.edges)
        XCTAssertEqual(view.topology.links.count, 1)
    }

    func testDocumentRejectsDuplicatesAndDropsRowsOfRemovedMembers() throws {
        let map = try generatedMap()
        let document = try StudioMapDocument.generated(map)
        let counter = try id("Counter", in: map), value = try id("value", in: map), render = try id("render", in: map)
        try document.connect(from: counter, to: render, label: nil, sourcePort: value, targetPort: "input:0")
        XCTAssertThrowsError(try document.connect(from: counter, to: render, label: nil, sourcePort: value, targetPort: "input:0"))
        // Another row between the same nodes is another link.
        try document.connect(from: counter, to: render, label: nil, targetPort: "input:0")

        XCTAssertThrowsError(try document.addPort(to: render, named: "  "))
        _ = try document.addPort(to: render, named: "extra")
        XCTAssertThrowsError(try document.addPort(to: render, named: "extra"))

        try document.removeNode(value)
        let wired = document.map.edges.filter { $0.from == counter && $0.to == render }
        XCTAssertEqual(wired.count, 2)
        XCTAssertTrue(wired.allSatisfy { $0.sourcePort == nil })
    }

    // MARK: Rows

    func testCardsListMembersParametersAndHandMadePorts() throws {
        let map = try generatedMap()
        let layout = CardPortLayout(map: map, edges: [])
        let counter = try id("Counter", in: map), render = try id("render", in: map)
        XCTAssertEqual(layout.ports(of: counter).map(\.title), ["value", "increment"])
        XCTAssertEqual(layout.ports(of: counter).map(\.id), [try id("value", in: map), try id("increment", in: map)])
        XCTAssertEqual(layout.ports(of: render).map(\.id), ["input:0", "output"])
        XCTAssertTrue(layout.addsPorts.isEmpty, "Declarations read from code have no + button")

        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "M", documentation: "")
        let port = try document.addPort(to: a, named: "speed")
        let handMade = CardPortLayout(map: document.map, edges: [CallMapEdge(from: a, to: "z", label: "", sourcePort: port)])
        XCTAssertEqual(handMade.ports(of: a), [CardPort(id: port, title: "speed", detail: "")])
        XCTAssertEqual(handMade.addsPorts, [a])
        XCTAssertTrue(handMade.linkedAnchors.contains(CardAnchor(nodeID: a, port: port, side: .output)))
        XCTAssertTrue(handMade.linkedAnchors.contains(CardAnchor(nodeID: "z", port: nil, side: .input)))
    }

    func testLongCardsSumUpTheirLastRows() {
        var map = ProjectMap(version: 1, project: "P", nodes: [], edges: [], editable: true)
        map.nodes.append(.init(id: "n", kind: .custom, name: "N", path: "", line: nil, documentation: nil, inputs: [],
                               output: nil, unresolvedCalls: [], properties: ["ports": (0..<20).map { "p\($0)" }]))
        let layout = CardPortLayout(map: map, edges: [])
        XCTAssertEqual(layout.shownPorts(of: "n").ports.count, CardPortLayout.maxRows)
        XCTAssertEqual(layout.shownPorts(of: "n").hidden, 8)
        XCTAssertEqual(CardGeometry.rowCount(layout, "n"), CardPortLayout.maxRows + 1)
        XCTAssertNil(layout.rowIndex(of: "port:p15", in: "n"))
        XCTAssertEqual(layout.rowIndex(of: "port:p3", in: "n"), 3)
    }

    // MARK: Geometry and wiring rules

    func testAnchorsSitOnRowEdgesAndWiresLeaveSideways() {
        let origin = NSPoint(x: 100, y: 50)
        let input = CardGeometry.anchorPoint(origin: origin, row: 2, side: .input)
        let output = CardGeometry.anchorPoint(origin: origin, row: 2, side: .output)
        XCTAssertEqual(input, NSPoint(x: 100, y: 50 + CardGeometry.headerHeight + 2.5 * CardGeometry.rowHeight))
        XCTAssertEqual(output.x, 100 + CardGeometry.width)
        XCTAssertEqual(output.y, input.y)
        XCTAssertEqual(CardGeometry.anchorPoint(origin: origin, row: nil, side: .input).y, 50 + CardGeometry.headerHeight / 2)
        XCTAssertEqual(CardGeometry.size(rows: 3, addButton: true).height,
                       CardGeometry.headerHeight + 3 * CardGeometry.rowHeight + CardGeometry.addButtonHeight + CardGeometry.bottomPadding)

        // Even a wire to a card behind the source leaves to the right and arrives from the left.
        let (c1, c2) = CardGeometry.wireControls(from: NSPoint(x: 300, y: 0), to: NSPoint(x: 100, y: 0))
        XCTAssertGreaterThan(c1.x, 300)
        XCTAssertLessThan(c2.x, 100)

        let candidates = [(key: "a", point: NSPoint(x: 0, y: 0)), (key: "b", point: NSPoint(x: 20, y: 0))]
        XCTAssertEqual(CardGeometry.snap(NSPoint(x: 14, y: 3), to: candidates, radius: 26)?.key, "b")
        XCTAssertNil(CardGeometry.snap(NSPoint(x: 100, y: 100), to: candidates, radius: 26))
    }

    func testWiresGoFromAnOutputToAnotherCardsInputOnce() {
        let out = CardAnchor(nodeID: "a", port: "x", side: .output)
        let into = CardAnchor(nodeID: "b", port: "y", side: .input)
        XCTAssertTrue(CardPortLayout.canConnect(out, into, existing: []))
        XCTAssertFalse(CardPortLayout.canConnect(into, out, existing: []))
        XCTAssertFalse(CardPortLayout.canConnect(out, CardAnchor(nodeID: "a", port: "z", side: .input), existing: []))
        XCTAssertFalse(CardPortLayout.canConnect(out, into, existing: [CallMapEdge(from: "a", to: "b", label: "", sourcePort: "x", targetPort: "y")]))
        XCTAssertTrue(CardPortLayout.canConnect(out, into, existing: [CallMapEdge(from: "a", to: "b", label: "")]))
    }

    // MARK: Canvas

    private func cardsCanvas(_ map: ProjectMap) -> CallMapCanvasView {
        let canvas = CallMapCanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), startsEmpty: true)
        canvas.graphStudioStyle = true
        canvas.setNodeStyle(.cards)
        let graph = ProjectGraphDisplay(map: map).graph(allNodes: true)
        canvas.setProjectGraph(nodes: graph.nodes, edges: graph.edges, modules: graph.modules, preservePositions: true, refit: false)
        canvas.setCardPorts(CardPortLayout(map: map, edges: graph.edges))
        canvas.setZoom(1)
        return canvas
    }

    func testCardsAreSizedByTheirRowsOnlyInTheCardsView() throws {
        let map = try generatedMap()
        let canvas = cardsCanvas(map)
        let counter = try XCTUnwrap(canvas.node(for: try id("Counter", in: map)))
        XCTAssertEqual(canvas.viewRect(for: counter).height, CardGeometry.size(rows: 2, addButton: false).height)
        canvas.setNodeStyle(.symbols)
        XCTAssertEqual(canvas.viewRect(for: counter).size, canvas.nodeWorldSize)
    }

    func testDraggingFromAnOutputSnapsToAnInputAndWires() throws {
        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "M", documentation: "")
        let b = try document.addNode(title: "B", module: "M", documentation: "")
        let out = try document.addPort(to: a, named: "result")
        let into = try document.addPort(to: b, named: "value")
        try document.moveNode(a, to: NSPoint(x: 40, y: 40))
        try document.moveNode(b, to: NSPoint(x: 500, y: 200))
        let canvas = cardsCanvas(document.map)
        var wired: [(CardAnchor, CardAnchor)] = []
        canvas.onConnectPorts = { wired.append(($0, $1)) }

        let start = try XCTUnwrap(canvas.anchorViewPoint(CardAnchor(nodeID: a, port: out, side: .output)))
        let target = try XCTUnwrap(canvas.anchorViewPoint(CardAnchor(nodeID: b, port: into, side: .input)))
        XCTAssertEqual(canvas.hitTestAnchor(at: start), CardAnchor(nodeID: a, port: out, side: .output))

        XCTAssertTrue(canvas.beginWire(at: start))
        canvas.moveWire(to: NSPoint(x: 300, y: 300))
        XCTAssertNil(canvas.wire?.snapped, "Far from every input")
        XCTAssertEqual(canvas.wire?.end, NSPoint(x: 300, y: 300))
        canvas.moveWire(to: NSPoint(x: target.x - 12, y: target.y + 10))
        XCTAssertEqual(canvas.wire?.snapped, CardAnchor(nodeID: b, port: into, side: .input))
        XCTAssertEqual(canvas.wire?.end, target, "The wire sticks to the anchor")
        canvas.endWire()
        XCTAssertNil(canvas.wire)
        XCTAssertEqual(wired.count, 1)
        XCTAssertEqual(wired.first?.0, CardAnchor(nodeID: a, port: out, side: .output))
        XCTAssertEqual(wired.first?.1, CardAnchor(nodeID: b, port: into, side: .input))

        // Dropped on empty canvas: nothing is wired. An input is not a place to start a wire.
        XCTAssertTrue(canvas.beginWire(at: start))
        canvas.moveWire(to: NSPoint(x: 1000, y: 20))
        canvas.endWire()
        XCTAssertEqual(wired.count, 1)
        XCTAssertFalse(canvas.beginWire(at: target))
    }

    func testTheStudioWiresRowsIntoTheMapAndUpdatesItsCounts() throws {
        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "M", documentation: "")
        let b = try document.addNode(title: "B", module: "M", documentation: "")
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "CardPortTests.\(UUID().uuidString)")!
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        try controller.showDocument(document)
        controller.setViewMode(.cards)
        XCTAssertTrue(controller.canvas.usesPortCards)

        controller.portNamePrompt = { "speed" }
        controller.canvas.onAddPort?(b)
        XCTAssertEqual(document.map.nodes.first { $0.id == b }?.properties?["ports"], ["speed"])
        XCTAssertEqual(controller.canvas.cardPorts.ports(of: b).map(\.title), ["speed"])

        controller.canvas.selectNode(a)
        let source = CardAnchor(nodeID: a, port: nil, side: .output)
        let target = CardAnchor(nodeID: b, port: CardPortLayout.manualPortID("speed"), side: .input)
        controller.canvas.onConnectPorts?(source, target)
        XCTAssertEqual(document.map.edges, [ProjectMap.Edge(from: a, to: b, kind: .connection, label: nil,
                                                             targetPort: CardPortLayout.manualPortID("speed"))])
        XCTAssertEqual(controller.canvas.edges.count, 1)
        XCTAssertTrue(controller.canvas.cardPorts.linkedAnchors.contains(target))
        XCTAssertEqual(controller.graphState.inspector.callees.map(\.id), [b], "The attribute graph sees the new link")
        XCTAssertEqual(controller.forceGraph.topology.links.count, 1)

        // Wiring the same rows again changes nothing.
        controller.canvas.onConnectPorts?(source, target)
        XCTAssertEqual(document.map.edges.count, 1)
    }

    // MARK: Canvas cost

    /// Panning reuses every node image; only nodes on screen are rendered; the id index follows a new graph.
    func testCanvasRendersNodeImagesOnceAndOnlyOnScreen() throws {
        for style in [CallMapNodeStyle.symbols, .compact, .cards] {
            let document = StudioMapDocument.newMap()
            var ids: [String] = []
            for index in 0..<40 {
                let id = try document.addNode(title: "N\(index)", module: "M", documentation: "")
                try document.moveNode(id, to: NSPoint(x: CGFloat(index) * 400, y: 100))
                ids.append(id)
            }
            let canvas = cardsCanvas(document.map)
            canvas.setNodeStyle(style)
            canvas.setZoom(1, around: .zero)
            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            let first = canvas.nodeSpriteRenderCount
            XCTAssertGreaterThan(first, 0)
            XCTAssertLessThan(first, 8, "Only the cards on screen are rendered")
            canvas.pan(by: NSPoint(x: 2.5, y: -1.5))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            XCTAssertEqual(canvas.nodeSpriteRenderCount, first, "Panning draws the cached images")
            canvas.selectNode(ids[0])
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            XCTAssertGreaterThan(canvas.nodeSpriteRenderCount, first, "A selected node is drawn anew")
        }
        let canvas = cardsCanvas(try generatedMap())
        XCTAssertNotNil(canvas.node(for: try id("Counter", in: try generatedMap())))
        canvas.setProjectGraph(nodes: [], edges: [], modules: [], preservePositions: true, refit: false)
        XCTAssertNil(canvas.node(for: try id("Counter", in: try generatedMap())))
    }
}
