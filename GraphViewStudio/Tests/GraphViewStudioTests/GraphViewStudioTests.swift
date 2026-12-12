import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class GraphViewStudioTests: XCTestCase {
    private func sampleMap() throws -> ProjectMap {
        let document = StudioMapDocument.newMap()
        let first = try document.addNode(title: "Entry", module: "Alpha", documentation: "First node")
        let second = try document.addNode(title: "Update", module: "Beta", documentation: "Second node")
        let third = try document.addNode(title: "Step", module: "Beta", documentation: "Third node")
        try document.connect(from: first, to: second, label: "calls")
        try document.connect(from: second, to: third, label: "calls")
        return document.map
    }

    func testGlobalGraphIncludesAllJSONNodesAndFilesViewRemainsAvailable() throws {
        let map = try ProjectMapGenerator.generate(sources: [
            "Sources/A.swift": "func a() { b() }",
            "Sources/B.swift": "func b() {}",
        ], project: "Example")
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(map)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), Set(map.nodes.map(\.id)))
        XCTAssertEqual(controller.canvas.edges.count, map.edges.count)

        controller.showProjectFiles()
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)),
                       Set(map.nodes.filter { $0.kind == .file }.map(\.id)))
        controller.setGraphScopeLocal(false)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), Set(map.nodes.map(\.id)))
    }

    func testLocalScopeTraversesBothDirectionsAndTracksSelectionAndDepth() throws {
        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "Alpha", documentation: "")
        let b = try document.addNode(title: "B", module: "Beta", documentation: "")
        let c = try document.addNode(title: "C", module: "Alpha", documentation: "")
        let d = try document.addNode(title: "D", module: "Alpha", documentation: "")
        let isolated = try document.addNode(title: "Isolated", module: "Alpha", documentation: "")
        try document.connect(from: a, to: b, label: "")
        try document.connect(from: c, to: b, label: "")
        try document.connect(from: c, to: d, label: "")
        try document.connect(from: b, to: a, label: "cycle")
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(document.map)
        controller.setViewMode(.canvas)
        let positions = controller.canvas.nodes.map(\.position)
        controller.canvas.selectNode(a)
        XCTAssertTrue(controller.graphState.isLocal)
        XCTAssertEqual(controller.graphState.localDepth, 2)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), [a, b, c])
        controller.setLocalDepth(1)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), [a, b])
        controller.setLocalDepth(2)
        controller.setModuleVisible("Beta", visible: false)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), [a, c])
        controller.focusNode(isolated)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), [isolated])
        controller.setGraphScopeLocal(false)
        XCTAssertEqual(Set(controller.canvas.visibleNodes.map(\.id)), [a, c, d, isolated])
        XCTAssertEqual(controller.canvas.nodes.map(\.position), positions)
        XCTAssertEqual(document.map.nodes.count, 5)
        controller.canvas.selectNode(a)
        controller.setModuleVisible("Alpha", visible: false)
        XCTAssertFalse(controller.graphState.isLocal)
        XCTAssertNil(controller.canvas.selectedNodeID)
    }

    func testLocalScopeResetsOnMapReplacementAndDeselection() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        controller.canvas.selectNode(map.nodes[0].id)
        XCTAssertTrue(controller.graphState.isLocal)
        controller.canvas.selectNode(nil)
        XCTAssertFalse(controller.graphState.isLocal)
        XCTAssertEqual(controller.canvas.visibleNodes.count, map.nodes.count)
        controller.canvas.selectNode(map.nodes[0].id)
        try controller.loadProjectMap(sampleMap())
        XCTAssertFalse(controller.graphState.isLocal)
        XCTAssertEqual(controller.canvas.visibleNodes.count, 3)
    }

    func testLocalScopeIsReactiveAndIgnoresUnrelatedChanges() throws {
        var map = try sampleMap()
        map.edges.append(try XCTUnwrap(map.edges.first))
        let display = ProjectGraphDisplay(map: map)
        let graph = display.graph(allNodes: true)
        XCTAssertEqual(graph.edges.count, map.edges.count)
        let state = ExplorerGraphState()
        state.replaceGraph(nodes: graph.nodes, edges: graph.edges, modules: graph.modules, project: display)
        let first = try XCTUnwrap(map.nodes.first { $0.name == "Entry" })
        state.select(first.id)
        XCTAssertEqual(state.localScope, Set(map.nodes.map(\.id)))
        let updates = state.graph.counter(for: .updates)
        state.setQuery("unrelated")
        XCTAssertEqual(state.localScope, Set(map.nodes.map(\.id)))
        XCTAssertEqual(state.graph.counter(for: .updates), updates)
        state.setDepth(1)
        XCTAssertEqual(state.localScope?.count, 2)
        XCTAssertGreaterThan(state.graph.counter(for: .updates), updates)
    }

    func testLocalScopeTraversesDeepGraphWithoutRecursion() {
        let count = 100_000
        let edges = (0..<count).map {
            CallMapEdge(from: String($0), to: String($0 + 1), label: "")
        }
        let state = ExplorerGraphState()
        state.replaceGraph(nodes: [], edges: edges, modules: [], project: nil)
        state.setDepth(count)
        state.select("0")
        XCTAssertEqual(state.localScope?.count, count + 1)
        XCTAssertTrue(state.localScope?.contains(String(count)) == true)
    }

    func testScopeControlsChangeVisibleNodesAndDepth() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        controller.setViewMode(.canvas)
        var pending = [controller.splitView.subviews[1]]
        var scope: NSSegmentedControl?
        var stepper: NSStepper?
        while let view = pending.popLast() {
            if let control = view as? NSSegmentedControl, control.identifier?.rawValue == "graphScope" {
                scope = control
            }
            if let control = view as? NSStepper { stepper = control }
            pending.append(contentsOf: view.subviews)
        }
        let scopeControl = try XCTUnwrap(scope)
        let depthControl = try XCTUnwrap(stepper)
        XCTAssertFalse(scopeControl.isEnabled(forSegment: 1))
        controller.canvas.selectNode(try XCTUnwrap(map.nodes.first { $0.name == "Entry" }?.id))
        XCTAssertEqual(scopeControl.selectedSegment, 1)
        XCTAssertTrue(depthControl.isEnabled)
        depthControl.intValue = 1
        depthControl.sendAction(try XCTUnwrap(depthControl.action), to: depthControl.target)
        XCTAssertEqual(controller.canvas.visibleNodes.count, 2)
        scopeControl.selectedSegment = 0
        scopeControl.sendAction(try XCTUnwrap(scopeControl.action), to: scopeControl.target)
        XCTAssertEqual(controller.canvas.visibleNodes.count, 3)
        XCTAssertFalse(depthControl.isEnabled)
        scopeControl.selectedSegment = 1
        scopeControl.sendAction(try XCTUnwrap(scopeControl.action), to: scopeControl.target)
        XCTAssertEqual(controller.canvas.visibleNodes.count, 2)
    }

    func testModuleTagsCoverEveryModuleWithCountsAndToggle() throws {
        let document = StudioMapDocument.newMap()
        _ = try document.addNode(title: "A", module: "Core", documentation: "")
        _ = try document.addNode(title: "A2", module: "Core", documentation: "")
        _ = try document.addNode(title: "B", module: "Framework", documentation: "")
        _ = try document.addNode(title: "C", module: "Other", documentation: "")
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(document.map)
        func tags() -> [String: ModuleTagButton] {
            var pending = [controller.splitView.subviews[0]]
            var found: [String: ModuleTagButton] = [:]
            while let view = pending.popLast() {
                if let tag = view as? ModuleTagButton { found[tag.module] = tag }
                pending.append(contentsOf: view.subviews)
            }
            return found
        }
        XCTAssertEqual(Set(tags().keys), ["Core", "Framework", "Other"], "Every module is a tag, not only Core and Framework")
        XCTAssertEqual(tags()["Core"]?.count, 2)
        XCTAssertTrue(tags().values.allSatisfy(\.isOn))

        try XCTUnwrap(tags()["Other"]).performClick(nil)
        XCTAssertEqual(controller.canvas.visibleModules, ["Core", "Framework"])
        XCTAssertEqual(tags()["Other"]?.isOn, false, "A hidden module's tag is off")
        try XCTUnwrap(tags()["Other"]).performClick(nil)
        XCTAssertEqual(controller.canvas.visibleModules, ["Core", "Framework", "Other"])

        controller.showModuleGroup("Framework")
        XCTAssertEqual(controller.canvas.visibleModules, ["Framework"])
        XCTAssertEqual(tags().filter { $0.value.isOn }.map(\.key), ["Framework"])
        controller.showModuleGroup("Missing")
        XCTAssertEqual(controller.canvas.visibleModules, ["Framework"])
    }

    func testModuleTagsWrapToTheWidth() {
        let flow = TagFlowView(frame: NSRect(x: 0, y: 0, width: 200, height: 0))
        let tags = (0..<6).map { ModuleTagButton(module: "Module\($0)", count: $0, color: .systemBlue, isOn: true) }
        flow.setTags(tags)
        XCTAssertGreaterThan(flow.contentHeight, ModuleTagButton.height, "Six tags do not fit on one 200-point line")
        XCTAssertTrue(tags.allSatisfy { $0.frame.maxX <= 200 })
        XCTAssertEqual(tags[0].frame.minY, 0)
        XCTAssertGreaterThan(tags[5].frame.minY, 0)
    }

    func testPathsAndNavigationHistoryHandleCyclesAndMapReplacement() throws {
        let document = StudioMapDocument.newMap()
        let a = try document.addNode(title: "A", module: "Core", documentation: "")
        let b = try document.addNode(title: "B", module: "Core", documentation: "")
        let c = try document.addNode(title: "C", module: "Framework", documentation: "")
        try document.connect(from: a, to: b, label: "")
        try document.connect(from: b, to: c, label: "")
        try document.connect(from: c, to: a, label: "")
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(document.map)
        controller.canvas.selectNode(a)
        XCTAssertEqual(controller.paths(outgoing: true).map(\.node.id), [b, c])
        XCTAssertEqual(controller.paths(outgoing: true).map(\.depth), [1, 2])
        XCTAssertEqual(controller.paths(outgoing: false).map(\.node.id), [c, b])
        controller.focusNode(b)
        controller.focusNode(c)
        XCTAssertEqual(controller.navigationHistory, [a, b, c])
        controller.focusNode(a)
        XCTAssertEqual(controller.navigationHistory, [a, b, c, a])
        try controller.loadProjectMap(sampleMap())
        XCTAssertTrue(controller.navigationHistory.isEmpty)
    }

    func testHistoryCanReturnFromFunctionViewToAnotherFile() throws {
        let map = try ProjectMapGenerator.generate(sources: [
            "Sources/A.swift": "func a() {}",
            "Sources/B.swift": "func b() {}",
        ], project: "Example")
        let fileA = try XCTUnwrap(map.nodes.first { $0.path == "Sources/A.swift" && $0.kind == .file })
        let functionB = try XCTUnwrap(map.nodes.first { $0.name == "b" && $0.kind == .function })
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(map)
        controller.focusNode(fileA.id)
        controller.focusNode(functionB.id)
        XCTAssertEqual(controller.navigationHistory, [fileA.id, functionB.id])
        controller.focusNode(fileA.id)
        XCTAssertEqual(controller.inspectedNodeID, fileA.id)
        XCTAssertNotNil(controller.canvas.node(for: fileA.id))
    }

    func testPanToolDoesNotMoveOrSelectNode() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        try controller.loadProjectMap(sampleMap())
        window.contentView?.layoutSubtreeIfNeeded()
        let node = try XCTUnwrap(controller.canvas.nodes.first)
        let position = node.position
        let rect = controller.canvas.viewRect(for: node)
        let start = controller.canvas.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let end = NSPoint(x: start.x + 30, y: start.y + 20)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: 1))
        }
        controller.setPanTool(true)
        let before = controller.canvas.panOffset
        controller.canvas.mouseDown(with: try event(.leftMouseDown, start))
        controller.canvas.mouseDragged(with: try event(.leftMouseDragged, end))
        controller.canvas.mouseUp(with: try event(.leftMouseUp, end))
        XCTAssertNotEqual(controller.canvas.panOffset, before)
        XCTAssertEqual(controller.canvas.node(for: node.id)?.position, position)
        XCTAssertNil(controller.canvas.selectedNodeID)
    }

    func testGraphToolbarKeepsStyleActionsAndCanvasSelection() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        window.contentView?.layoutSubtreeIfNeeded()
        controller.modeSwitcher.layoutSubtreeIfNeeded()
        var pending: [NSView] = [controller.modeToolbar]
        var buttons: [String: StudioTitlebarButton] = [:]
        while let view = pending.popLast() {
            if let button = view as? StudioTitlebarButton { buttons[button.title] = button }
            pending.append(contentsOf: view.subviews)
        }
        for title in ["Global", "Paths", "History"] {
            XCTAssertNotNil(buttons[title])
        }
        // Canvas, Symbols and Cards are hidden from the toolbar; their views still work.
        for title in ["Canvas", "Symbols", "Cards"] {
            XCTAssertNil(buttons[title], title)
        }
        let graph = try XCTUnwrap(buttons["Global"])
        XCTAssertTrue(graph.isSelected)
        XCTAssertFalse(controller.forceGraph.isHidden)
        XCTAssertTrue(controller.canvas.isHidden)
        XCTAssertEqual(graph.frame.height, 30, accuracy: 0.1)
        XCTAssertGreaterThan(try XCTUnwrap(graph.layer).borderWidth, 0)
        controller.setViewMode(.canvas)
        XCTAssertFalse(graph.isSelected)
        XCTAssertTrue(controller.forceGraph.isHidden)
        XCTAssertFalse(controller.canvas.isHidden)
        controller.setViewMode(.cards)
        XCTAssertEqual(controller.canvas.nodeStyle, .cards)
        controller.setViewMode(.canvas)
        XCTAssertEqual(controller.canvas.nodeStyle, .compact, "Canvas has its own node style")
        XCTAssertTrue(window.firstResponder === controller.canvas)
        controller.setViewMode(.symbols)
        XCTAssertEqual(controller.canvas.nodeStyle, .symbols)
        controller.setViewMode(.canvas)
        XCTAssertEqual(controller.canvas.nodeStyle, .compact)
        XCTAssertNotEqual(controller.canvas.nodeWorldSize, NSSize(width: 132, height: 132), "Canvas nodes differ from Symbols")
        XCTAssertNotNil(buttons["Paths"]?.action)
        XCTAssertNotNil(buttons["History"]?.action)
        window.setContentSize(NSSize(width: 900, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        let panel = controller.modeToolbar
        for button in buttons.values {
            let frame = button.convert(button.bounds, to: panel)
            XCTAssertGreaterThanOrEqual(frame.minX, panel.bounds.minX)
            XCTAssertLessThanOrEqual(frame.maxX, panel.bounds.maxX)
        }
    }

    func testTitlebarContainsFunctionalMapTools() throws {
        let document = StudioMapDocument.newMap()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        let controller = GraphStudioViewController()
        try controller.openMap(at: url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.contentView?.layoutSubtreeIfNeeded()
        var pending = [controller.titlebarControls, controller.bottomBar]
        var buttons: [String: NSButton] = [:]
        while let view = pending.popLast() {
            if let button = view as? NSButton, let label = button.toolTip { buttons[label] = button }
            pending.append(contentsOf: view.subviews)
        }
        for label in ["Select and move nodes", "Pan the canvas", "Add node", "Add connection",
                      "Save map", "Export canvas image", "Zoom out", "Zoom in", "Fit graph", "Reset zoom"] {
            XCTAssertTrue(try XCTUnwrap(buttons[label]).isEnabled)
        }
        let select = try XCTUnwrap(buttons["Select and move nodes"] as? StudioTitlebarButton)
        let pan = try XCTUnwrap(buttons["Pan the canvas"] as? StudioTitlebarButton)
        XCTAssertTrue(select.isSelected)
        XCTAssertFalse(pan.isSelected)
        pan.performClick(nil)
        XCTAssertTrue(controller.canvas.panOnly)
        XCTAssertTrue(pan.isSelected)
        XCTAssertFalse(select.isSelected)
        select.performClick(nil)
        XCTAssertFalse(controller.canvas.panOnly)
        XCTAssertTrue(select.isSelected)
        XCTAssertTrue(controller.closeMap())
        XCTAssertFalse(try XCTUnwrap(buttons["Save map"]).isEnabled)
    }

    func testTitlebarZoomPresetsAndResetPreserveNodePositions() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(sampleMap())
        let before = controller.canvas.nodes.map(\.position)
        let controls = controller.bottomBar
        let preset = try XCTUnwrap(controller.zoomMenu().items.first { $0.title == "150%" })
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(preset.action), to: preset.target, from: preset))
        XCTAssertEqual(controller.forceGraph.zoom, 1.5, accuracy: 0.001, "Zoom targets the active Graph view")
        var pending: [NSView] = [controls]
        var reset: NSButton?
        while let view = pending.popLast() {
            if let button = view as? NSButton, button.toolTip == "Reset zoom" { reset = button }
            pending.append(contentsOf: view.subviews)
        }
        try XCTUnwrap(reset).performClick(nil)
        XCTAssertEqual(controller.forceGraph.zoom, 1, accuracy: 0.001)
        XCTAssertEqual(controller.canvas.nodes.map(\.position), before)
    }

    func testTitlebarButtonHoverAndSelection() throws {
        let button = StudioTitlebarButton(frame: NSRect(x: 0, y: 0, width: 32, height: 30))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
                                                     modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let normal = button.layer?.backgroundColor
        button.mouseEntered(with: event)
        let hovered = button.layer?.backgroundColor
        XCTAssertNotEqual(normal, hovered)
        button.isSelected = true
        let selected = button.layer?.backgroundColor
        XCTAssertNotEqual(selected, hovered)
        button.mouseExited(with: event)
        XCTAssertEqual(button.layer?.backgroundColor, selected)
        button.isEnabled = false
        XCTAssertEqual(button.layer?.backgroundColor, normal)
        XCTAssertLessThan(button.alphaValue, 1)
        button.isEnabled = true
        XCTAssertEqual(button.layer?.backgroundColor, selected)
    }

    func testTitlebarSelectionUsesSquareRoundedBackground() throws {
        let controller = GraphStudioViewController()
        let controls = controller.bottomBar
        controls.layoutSubtreeIfNeeded()
        var pending: [NSView] = [controls]
        var selection: StudioTitlebarButton?
        while let view = pending.popLast() {
            if let button = view as? StudioTitlebarButton, button.toolTip == "Select and move nodes" {
                selection = button
            }
            pending.append(contentsOf: view.subviews)
        }
        let button = try XCTUnwrap(selection)
        XCTAssertEqual(button.bounds.width, 36, accuracy: 0.1)
        XCTAssertEqual(button.bounds.height, 32, accuracy: 0.1,
                       "Frame: \(button.frame), insets: \(button.alignmentRectInsets)")
        XCTAssertEqual(try XCTUnwrap(button.layer).cornerRadius, 6, accuracy: 0.1)
    }

    func testExpandedTitlebarKeepsContentBelowNativeControls() {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.addTitlebarAccessoryViewController(controller.titleAccessory)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 900, height: 600))
        for _ in 0..<3 {
            controller.useExpandedTitlebar(in: window)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
            let titlebarHeight = window.contentView!.bounds.height - window.contentLayoutRect.height
            XCTAssertGreaterThanOrEqual(titlebarHeight, 48)
            XCTAssertLessThanOrEqual(titlebarHeight, 60)
            XCTAssertTrue(window.toolbar?.items.contains(where: { $0.view === controller.titlebarControls }) == true)
            let top = controller.view.convert(NSPoint(x: 0, y: controller.splitView.frame.maxY), to: nil).y
            XCTAssertEqual(top, window.contentLayoutRect.maxY, accuracy: 1,
                           "Split: \(controller.splitView.frame), root: \(controller.view.frame), layout: \(window.contentLayoutRect)")
            controller.useStandardContentLayout()
            XCTAssertNil(window.toolbar)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.splitView.frame.maxY, controller.view.bounds.maxY, accuracy: 1)
        }
    }

    func testCanvasExportWritesPNG() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        try controller.loadProjectMap(sampleMap())
        window.contentView?.layoutSubtreeIfNeeded()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.exportCanvas(to: url)
        let data = try Data(contentsOf: url)
        XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertNotNil(NSBitmapImageRep(data: data))
    }

    func testStudioStartsAndClosesWithoutLoadingTheBuiltInCatalog() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        XCTAssertTrue(controller.canvas.nodes.isEmpty)
        XCTAssertTrue(controller.canvas.edges.isEmpty)
        XCTAssertTrue(controller.filteredNodes.isEmpty)
        let map = try ProjectMapGenerator.generate(sources: ["Sources/Example.swift": "func sample() {}"], project: "Example")
        try controller.loadProjectMap(map)
        XCTAssertEqual(controller.canvas.nodes.count, map.nodes.count)
        XCTAssertTrue(controller.closeMap())
        XCTAssertTrue(controller.canvas.nodes.isEmpty)
        XCTAssertTrue(controller.filteredNodes.isEmpty)
        XCTAssertNil(controller.inspectedNodeID)
    }

    func testWelcomeDoesNotOfferTheBuiltInCatalog() {
        let welcome = WelcomeViewController(history: RecentMapsStore())
        welcome.loadViewIfNeeded()
        var pending = [welcome.view]
        var titles: [String] = []
        while let view = pending.popLast() {
            if let button = view as? NSButton { titles.append(button.title) }
            pending.append(contentsOf: view.subviews)
        }
        XCTAssertFalse(titles.contains("Explore Built-in Map"))
    }

    func testExplorerHasNoQuickActionsAndUsesFullWidthInspectorActions() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        window.setContentSize(NSSize(width: 1400, height: 850))
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Example", module: "General", documentation: "")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        try controller.openMap(at: url)
        controller.canvas.selectNode(id)
        window.contentView?.layoutSubtreeIfNeeded()
        func button(_ title: String, in root: NSView) -> NSButton? {
            var pending = [root]
            while let view = pending.popLast() {
                if let button = view as? NSButton, button.title == title { return button }
                pending.append(contentsOf: view.subviews)
            }
            return nil
        }
        let sidebar = controller.splitView.subviews[0]
        let inspector = controller.splitView.subviews[2]
        XCTAssertGreaterThan(sidebar.bounds.width, 200)
        XCTAssertGreaterThan(inspector.bounds.width, 200)
        XCTAssertNil(button("Open Map…", in: sidebar), "Quick actions live in the File menu and the command palette")
        let edit = try XCTUnwrap(button("Edit Node…", in: inspector))
        XCTAssertGreaterThan(edit.frame.width, inspector.bounds.width - 35)
        let cell = try XCTUnwrap(edit.cell as? NSButtonCell)
        XCTAssertGreaterThanOrEqual(cell.imageRect(forBounds: edit.bounds).minX, 8)
    }

    func testNavigatorGroupsMapNodesAndSelectsFilteredRows() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        controller.search("Step")
        var pending = [controller.splitView.subviews[0]]
        var table: NSTableView?
        while let view = pending.popLast() {
            if let found = view as? NSTableView { table = found }
            pending.append(contentsOf: view.subviews)
        }
        let navigator = try XCTUnwrap(table)
        XCTAssertEqual(navigator.numberOfRows, 2)
        XCTAssertFalse(controller.tableView(navigator, shouldSelectRow: 0))
        navigator.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertEqual(controller.inspectedNodeID, map.nodes.first { $0.name == "Step" }?.id)
    }

    func testSidebarModuleShortcutsAndCollapsibleNodes() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        try controller.loadProjectMap(sampleMap())
        func find<T: NSView>(_ id: String, as type: T.Type) -> T? {
            var pending = [controller.splitView.subviews[0]]
            while let view = pending.popLast() {
                if view.identifier?.rawValue == id, let match = view as? T { return match }
                pending.append(contentsOf: view.subviews)
            }
            return nil
        }
        let all = try XCTUnwrap(find("modulesAll", as: NSButton.self))
        let none = try XCTUnwrap(find("modulesNone", as: NSButton.self))
        none.performClick(nil)
        XCTAssertTrue(controller.canvas.visibleModules.isEmpty)
        let alpha = try XCTUnwrap(find("tag:Alpha", as: ModuleTagButton.self))
        XCTAssertFalse(alpha.isHiddenOrHasHiddenAncestor)
        alpha.performClick(nil)
        XCTAssertEqual(controller.canvas.visibleModules, ["Alpha"])
        all.performClick(nil)
        XCTAssertEqual(controller.canvas.visibleModules, Set(controller.canvas.orderedModules))
        var pending = [controller.splitView.subviews[0]]
        var navigator: NSTableView?
        while let view = pending.popLast() {
            if let table = view as? NSTableView { navigator = table }
            pending.append(contentsOf: view.subviews)
        }
        let table = try XCTUnwrap(navigator)
        let nodes = try XCTUnwrap(find("nodesSection", as: NSButton.self))
        nodes.performClick(nil)
        XCTAssertTrue(table.isHiddenOrHasHiddenAncestor)
        nodes.performClick(nil)
        XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
    }

    func testCommandPaletteOffersOnlyTheShownViews() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(sampleMap())
        let titles = (controller.commandPalette.provider?("view") ?? []).map(\.title)
        XCTAssertTrue(titles.contains("Show Global View"), "\(titles)")
        XCTAssertTrue(titles.contains("Show Memory View"))
        for hidden in ["Canvas", "Symbols", "Cards"] {
            XCTAssertFalse(titles.contains("Show \(hidden) View"), hidden)
        }
    }

    func testNodeTreeListsOnlyVisibleModules() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(sampleMap())
        let all = controller.canvas.orderedModules
        XCTAssertGreaterThan(all.count, 1)
        XCTAssertEqual(controller.navigatorModules, all)
        controller.setModuleVisible(all[0], visible: false)
        XCTAssertEqual(controller.navigatorModules, Array(all.dropFirst()))
        controller.showModuleGroup(all[1])
        XCTAssertEqual(controller.navigatorModules, [all[1]])
        controller.search("")
        XCTAssertEqual(controller.navigatorModules, [all[1]], "A new search keeps hidden modules out")
        controller.setModuleVisible(all[0], visible: true)
        XCTAssertEqual(controller.navigatorModules, [all[0], all[1]])
    }

    func testNodeTreeModulesStartCollapsedAndOpenForSelectionAndSearch() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(sampleMap())
        XCTAssertEqual(controller.navigatorModules, ["Alpha", "Beta"])
        XCTAssertEqual(controller.navigatorNodeTitles, [], "Every module starts collapsed")

        controller.toggleNavigatorModule("Beta")
        XCTAssertEqual(controller.navigatorNodeTitles, ["Update", "Step"])
        controller.toggleNavigatorModule("Beta")
        XCTAssertEqual(controller.navigatorNodeTitles, [])

        let entry = try XCTUnwrap(controller.canvas.nodes.first { $0.title == "Entry" })
        controller.focusNode(entry.id)
        XCTAssertEqual(controller.navigatorNodeTitles, ["Entry"], "Selecting a node opens its module")
        controller.toggleNavigatorModule("Alpha")
        controller.search("")
        XCTAssertEqual(controller.navigatorNodeTitles, [], "A module closed by hand stays closed for the same selection")

        controller.search("Step")
        XCTAssertEqual(controller.navigatorNodeTitles, ["Step"], "A search opens the modules with matches")
        controller.search("")
        XCTAssertEqual(controller.navigatorNodeTitles, [], "Clearing the search closes them again")
    }

    func testCollapsedSidebarSectionsStayAtTheTop() throws {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "GraphViewStudioTests.collapse")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.setNavigationVisible(true, animated: false, persist: false)
        try controller.loadProjectMap(sampleMap())
        let sidebar = controller.splitView.subviews[0]
        func find(_ id: String) -> NSView? {
            var pending: [NSView] = [sidebar]
            while let view = pending.popLast() {
                if view.identifier?.rawValue == id { return view }
                pending.append(contentsOf: view.subviews)
            }
            return nil
        }
        func distanceFromTop(_ view: NSView) -> CGFloat {
            window.contentView?.layoutSubtreeIfNeeded()
            let frame = view.convert(view.bounds, to: sidebar)
            return sidebar.isFlipped ? frame.minY : sidebar.bounds.height - frame.maxY
        }
        let modules = try XCTUnwrap(find("modulesSection") as? NSButton)
        let nodes = try XCTUnwrap(find("nodesSection") as? NSButton)
        let expandedTop = distanceFromTop(modules)
        modules.performClick(nil)
        nodes.performClick(nil)
        XCTAssertEqual(distanceFromTop(modules), expandedTop, accuracy: 1, "Collapsing must not push the sections down")
        XCTAssertLessThan(distanceFromTop(nodes), 250)
        nodes.performClick(nil)
        modules.performClick(nil)
        XCTAssertEqual(distanceFromTop(modules), expandedTop, accuracy: 1)
    }

    func testSidebarSearchShortcutFocusesSearch() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.focusSearch()
        var pending = [controller.splitView.subviews[0]]
        var field: NSSearchField?
        while let view = pending.popLast() {
            if let search = view as? NSSearchField { field = search }
            pending.append(contentsOf: view.subviews)
        }
        let search = try XCTUnwrap(field)
        XCTAssertTrue(window.firstResponder === search.currentEditor())
    }

    func testSidebarAndDetailsUseOverlayScrollers() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let sidebar = controller.splitView.subviews[0]
        let details = controller.splitView.subviews[2]
        func scrollViews(in root: NSView) -> [NSScrollView] {
            var pending = [root]
            var result: [NSScrollView] = []
            while let view = pending.popLast() {
                if let scroll = view as? NSScrollView { result.append(scroll) }
                pending.append(contentsOf: view.subviews)
            }
            return result
        }
        let sidebarScrolls = scrollViews(in: sidebar)
        let detailsScrolls = scrollViews(in: details)
        // The navigator, the module tags, the nodes, and the Flow view's library.
        XCTAssertEqual(sidebarScrolls.count, 4)
        XCTAssertEqual(detailsScrolls.count, 1)
        for scroll in sidebarScrolls + detailsScrolls {
            XCTAssertTrue(scroll.hasVerticalScroller)
            XCTAssertEqual(scroll.scrollerStyle, .overlay)
            XCTAssertTrue(scroll.autohidesScrollers)
            XCTAssertFalse(scroll.drawsBackground)
        }
    }

    func testSidebarUsesAvailableHeightForNodes() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        try controller.loadProjectMap(sampleMap())
        window.contentView?.layoutSubtreeIfNeeded()
        var pending = [controller.splitView.subviews[0]]
        var navigator: NSTableView?
        while let view = pending.popLast() {
            if let table = view as? NSTableView { navigator = table }
            pending.append(contentsOf: view.subviews)
        }
        let scroll = try XCTUnwrap(try XCTUnwrap(navigator).enclosingScrollView)
        XCTAssertGreaterThan(scroll.bounds.height, 200, "Sidebar: \(controller.splitView.subviews[0].frame), nodes: \(scroll.frame), parent: \(String(describing: scroll.superview?.frame)), root: \(String(describing: scroll.superview?.superview?.frame))")
    }

    func testNavigatorModuleHeadersToggleTheirNodes() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(sampleMap())
        var pending = [controller.splitView.subviews[0]]
        var navigator: NSTableView?
        while let view = pending.popLast() {
            if let table = view as? NSTableView { navigator = table }
            pending.append(contentsOf: view.subviews)
        }
        let table = try XCTUnwrap(navigator)
        // Modules start collapsed: only the two headers.
        XCTAssertEqual(table.numberOfRows, 2)
        let header = try XCTUnwrap(controller.tableView(table, viewFor: table.tableColumns.first, row: 0) as? NSButton)
        header.performClick(nil)
        XCTAssertEqual(table.numberOfRows, 3)
        let expanded = try XCTUnwrap(controller.tableView(table, viewFor: table.tableColumns.first, row: 0) as? NSButton)
        expanded.performClick(nil)
        XCTAssertEqual(table.numberOfRows, 2)
    }

    func testStudioCanvasUsesCompactNodeGeometryWithoutChangingSharedCanvas() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let shared = CallMapCanvasView()
        let node = try XCTUnwrap(shared.nodes.first)
        let rect = controller.canvas.viewRect(for: node)
        XCTAssertTrue(controller.canvas.graphStudioStyle)
        XCTAssertEqual(rect.width, rect.height, accuracy: 0.01)
        let sharedRect = shared.viewRect(for: try XCTUnwrap(shared.nodes.first))
        XCTAssertFalse(shared.graphStudioStyle)
        XCTAssertGreaterThan(sharedRect.width, sharedRect.height * 2)
    }

    func testInspectorAppearanceControlsUpdateSelectedNode() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Node", module: "General", documentation: "Keep this documentation",
                                      colorHex: "#FF0000", symbolName: "star.fill")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        let controller = GraphStudioViewController()
        try controller.openMap(at: url)
        controller.canvas.selectNode(id)
        func button(_ identifier: String) -> NSButton? {
            var pending = [controller.splitView.subviews[2]]
            while let view = pending.popLast() {
                if let button = view as? NSButton, button.identifier?.rawValue == identifier { return button }
                pending.append(contentsOf: view.subviews)
            }
            return nil
        }
        try XCTUnwrap(button("color:#3478F6")).performClick(nil)
        XCTAssertEqual(controller.document?.map.nodes.first?.colorHex, "#3478F6")
        try XCTUnwrap(button("symbol:bolt.fill")).performClick(nil)
        XCTAssertEqual(controller.document?.map.nodes.first?.symbolName, "bolt.fill")
        XCTAssertEqual(controller.canvas.node(for: id)?.sfSymbolName, "bolt.fill")
        XCTAssertEqual(controller.document?.map.nodes.first?.module, "General")
        XCTAssertEqual(controller.document?.map.nodes.first?.documentation, "Keep this documentation")
        XCTAssertTrue(try XCTUnwrap(controller.document).isEdited)
    }

    func testNodeAppearancePickerSupportsPresetsAndCustomValues() throws {
        let picker = NodeAppearancePicker(existing: nil, defaultColor: .systemGray)
        func control<T: NSView>(_ id: String, as type: T.Type) throws -> T {
            var pending: [NSView] = [picker]
            while let view = pending.popLast() {
                if view.identifier?.rawValue == id, let control = view as? T { return control }
                pending.append(contentsOf: view.subviews)
            }
            return try XCTUnwrap(nil as T?, "Missing control \(id)")
        }
        try control("color:#E74C3C", as: NSButton.self).performClick(nil)
        XCTAssertEqual(try picker.selectedAppearance().colorHex, "#E74C3C")
        try control("symbol:cube.fill", as: NSButton.self).performClick(nil)
        XCTAssertEqual(try picker.selectedAppearance().symbolName, "cube.fill")

        let well = try control("customColor", as: NSColorWell.self)
        well.color = try XCTUnwrap(NodeAppearance.color(from: "#123456"))
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(well.action), to: well.target, from: well))
        XCTAssertEqual(try picker.selectedAppearance().colorHex, "#123456")

        let search = try control("symbolSearch", as: NSSearchField.self)
        search.stringValue = "gear"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try control("symbol:gearshape.fill", as: NSButton.self).performClick(nil)
        XCTAssertEqual(search.stringValue, "")
        XCTAssertEqual(try picker.selectedAppearance().symbolName, "gearshape.fill")
        try control("defaultSymbol", as: NSButton.self).performClick(nil)
        XCTAssertNil(try picker.selectedAppearance().symbolName)
        search.stringValue = "house.fill"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertNotNil(try control("symbol:house.fill", as: NSButton.self))
        XCTAssertEqual(try picker.selectedAppearance().symbolName, "house.fill")
        search.stringValue = "not.a.real.symbol.123456789"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertThrowsError(try picker.selectedAppearance())
    }

    func testNodeAppearancePickerPreservesUnchangedValues() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Node", module: "General", documentation: "")
        var node = try XCTUnwrap(document.map.nodes.first { $0.id == id })
        node.colorHex = "#123456"
        node.symbolName = "unavailable.symbol.123456789"
        let picker = NodeAppearancePicker(existing: node, defaultColor: .systemGray)
        let unchanged = try picker.selectedAppearance()
        XCTAssertEqual(unchanged.colorHex, "#123456")
        XCTAssertEqual(unchanged.symbolName, node.symbolName)
        let newPicker = NodeAppearancePicker(existing: nil, defaultColor: .systemGray)
        XCTAssertNil(try newPicker.selectedAppearance().colorHex)
        XCTAssertNil(try newPicker.selectedAppearance().symbolName)
    }

    func testNodeEditorFitsAppearanceAndDocumentation() throws {
        let form = NodeEditorForm(existing: nil)
        XCTAssertGreaterThan(form.frame.height, 300)
        form.layoutSubtreeIfNeeded()
        var pending: [NSView] = [form]
        var search: NSSearchField?
        var documentation: NSScrollView?
        var appearanceControls: [NSView] = []
        while let view = pending.popLast() {
            if view.identifier?.rawValue == "symbolSearch" { search = view as? NSSearchField }
            if view.identifier?.rawValue == "nodeDocumentation" { documentation = view as? NSScrollView }
            if ["color:#2ECC71", "customColor", "symbol:cube.fill", "symbol:doc.fill", "defaultSymbol"]
                .contains(view.identifier?.rawValue ?? "") {
                appearanceControls.append(view)
            }
            pending.append(contentsOf: view.subviews)
        }
        XCTAssertEqual(appearanceControls.count, 5)
        for control in appearanceControls {
            let frame = control.convert(control.bounds, to: form)
            XCTAssertTrue(form.bounds.contains(frame), "Control \(String(describing: control.identifier)) outside form: \(frame)")
        }
        let searchFrame = try XCTUnwrap(search).convert(try XCTUnwrap(search).bounds, to: form)
        let documentationFrame = try XCTUnwrap(documentation).convert(try XCTUnwrap(documentation).bounds, to: form)
        XCTAssertGreaterThanOrEqual(searchFrame.minY, form.bounds.minY)
        XCTAssertLessThanOrEqual(searchFrame.maxY, form.bounds.maxY)
        XCTAssertGreaterThanOrEqual(documentationFrame.minY, form.bounds.minY)
        XCTAssertLessThanOrEqual(documentationFrame.maxY, form.bounds.maxY)
        XCTAssertFalse(searchFrame.intersects(documentationFrame))
        let picker = try XCTUnwrap(search?.superview as? NodeAppearancePicker)
        search?.stringValue = "not.a.real.symbol.123456789"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        form.layoutSubtreeIfNeeded()
        let updatedFrame = try XCTUnwrap(search).convert(try XCTUnwrap(search).bounds, to: form)
        let updatedDocumentation = try XCTUnwrap(documentation).convert(try XCTUnwrap(documentation).bounds, to: form)
        XCTAssertGreaterThanOrEqual(updatedDocumentation.minY, form.bounds.minY)
        XCTAssertFalse(updatedFrame.intersects(updatedDocumentation))
    }

    func testNodeEditorAppliesAppearanceWhenCreatingAndEditing() throws {
        func control<T: NSView>(_ id: String, in root: NSView, as type: T.Type) throws -> T {
            var pending = [root]
            while let view = pending.popLast() {
                if view.identifier?.rawValue == id, let control = view as? T { return control }
                pending.append(contentsOf: view.subviews)
            }
            return try XCTUnwrap(nil as T?, "Missing control \(id)")
        }
        let document = StudioMapDocument.newMap()
        let newForm = NodeEditorForm(existing: nil)
        try control("nodeTitle", in: newForm, as: NSTextField.self).stringValue = "Example"
        try control("color:#2ECC71", in: newForm, as: NSButton.self).performClick(nil)
        try control("symbol:bolt.fill", in: newForm, as: NSButton.self).performClick(nil)
        let newValues = try newForm.values()
        let id = try document.addNode(title: newValues.title, module: newValues.module, documentation: newValues.documentation,
                                      colorHex: newValues.colorHex, symbolName: newValues.symbolName)
        let editForm = NodeEditorForm(existing: try XCTUnwrap(document.map.nodes.first))
        try control("color:#3478F6", in: editForm, as: NSButton.self).performClick(nil)
        try control("defaultSymbol", in: editForm, as: NSButton.self).performClick(nil)
        let editValues = try editForm.values()
        try document.updateNode(id, title: editValues.title, module: editValues.module, documentation: editValues.documentation,
                                colorHex: editValues.colorHex, symbolName: editValues.symbolName)
        XCTAssertEqual(document.map.nodes.first?.name, "Example")
        XCTAssertEqual(document.map.nodes.first?.colorHex, "#3478F6")
        XCTAssertNil(document.map.nodes.first?.symbolName)
    }

    func testMinimapNavigatesCanvasAndRespectsVisibleModules() throws {
        let canvas = CallMapCanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        canvas.graphStudioStyle = true
        let minimap = StudioMinimapView(canvas: canvas)
        minimap.frame = NSRect(x: 0, y: 0, width: 180, height: 130)
        let node = try XCTUnwrap(canvas.visibleNodes.first)
        let worldPoint = NSPoint(x: node.position.x + canvas.nodeWorldSize.width / 2,
                                 y: node.position.y + canvas.nodeWorldSize.height / 2)
        let point = try XCTUnwrap(minimap.mapPoint(forWorld: worldPoint))
        minimap.navigate(to: point)
        XCTAssertEqual(canvas.viewToWorld(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)).x, worldPoint.x, accuracy: 0.01)
        XCTAssertEqual(canvas.viewToWorld(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)).y, worldPoint.y, accuracy: 0.01)
        canvas.setVisibleModules([], refit: false)
        XCTAssertNil(minimap.mapPoint(forWorld: worldPoint))
    }

    func testGeneratedNodesDoNotOverlapInStudio() throws {
        let document = StudioMapDocument.newMap()
        let first = try document.addNode(title: "First", module: "General", documentation: "")
        let second = try document.addNode(title: "Second", module: "General", documentation: "")
        var map = document.map
        for index in map.nodes.indices {
            map.nodes[index].x = nil
            map.nodes[index].y = nil
        }
        let nodes = ProjectGraphDisplay(map: map).graph().nodes
        let canvas = CallMapCanvasView()
        canvas.graphStudioStyle = true
        let firstNode = try XCTUnwrap(nodes.first { $0.id == first })
        let secondNode = try XCTUnwrap(nodes.first { $0.id == second })
        XCTAssertFalse(canvas.viewRect(for: firstNode).intersects(canvas.viewRect(for: secondNode)))
    }

    func testNodeAppearancePersistsAndDrivesCanvas() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Styled", module: "Example", documentation: "",
                                      colorHex: "#E63946", symbolName: "star.fill")
        try document.updateNode(id, title: "Styled", module: "Example", documentation: "",
                                colorHex: "#1280FF", symbolName: "heart.fill")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        let restored = try StudioMapDocument.open(at: url)
        let graph = ProjectGraphDisplay(map: restored.map).graph()
        let node = try XCTUnwrap(graph.nodes.first { $0.id == id })
        XCTAssertEqual(node.sfSymbolName, "heart.fill")
        let color = try XCTUnwrap(node.color.usingColorSpace(.sRGB))
        XCTAssertEqual(color.redComponent, 18.0 / 255, accuracy: 0.001)
        XCTAssertEqual(color.greenComponent, 128.0 / 255, accuracy: 0.001)
        XCTAssertEqual(color.blueComponent, 1, accuracy: 0.001)
        XCTAssertEqual(restored.map.nodes.first?.colorHex, "#1280FF")
        XCTAssertEqual(restored.map.nodes.first?.symbolName, "heart.fill")
    }

    func testNodeAppearanceRejectsInvalidInputWithoutChangingMap() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Node", module: "General", documentation: "")
        let before = document.map
        XCTAssertThrowsError(try document.updateNode(id, title: "Node", module: "General", documentation: "",
                                                    colorHex: "#XY1234", symbolName: "star.fill"))
        XCTAssertThrowsError(try document.updateNode(id, title: "Node", module: "General", documentation: "",
                                                    colorHex: "#FF0000", symbolName: "invalid.symbol.123456789"))
        XCTAssertEqual(document.map, before)
    }

    func testUnavailableSymbolFromAnotherMacIsReportedButMapRemainsEditable() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Node", module: "General", documentation: "")
        var map = document.map
        map.nodes[0].symbolName = "unavailable.symbol.123456789"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(map).write(to: url)
        let controller = GraphStudioViewController()
        try controller.openMap(at: url)
        controller.canvas.selectNode(id)
        var pending = [controller.splitView.subviews[2]]
        var warning = false
        while let view = pending.popLast() {
            if let label = view as? NSTextField, label.stringValue.contains("not available on this Mac") { warning = true }
            pending.append(contentsOf: view.subviews)
        }
        XCTAssertTrue(warning)
        try XCTUnwrap(controller.document).updateNode(id, title: "Renamed", module: "General", documentation: "",
                                                       symbolName: map.nodes[0].symbolName)
    }

    func testEditableMapRoundTripsNodesConnectionsAndPositions() throws {
        let document = StudioMapDocument.newMap()
        let first = try document.addNode(title: "First", module: "Example", documentation: "Documentation")
        let second = try document.addNode(title: "Second", module: "Example", documentation: "")
        try document.connect(from: first, to: second, label: "depends on")
        let edge = try XCTUnwrap(document.map.edges.first)
        try document.updateConnection(edge, from: second, to: first, label: "calls")
        try document.moveNode(first, to: NSPoint(x: 125, y: 240))
        try document.updateNode(first, title: "Updated", module: "Example", documentation: "New documentation")
        XCTAssertTrue(document.isEdited)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        XCTAssertFalse(document.isEdited)
        let restored = try StudioMapDocument.open(at: url)
        XCTAssertEqual(restored.map, document.map)
        let node = try XCTUnwrap(restored.map.nodes.first { $0.id == first })
        XCTAssertEqual(node.name, "Updated")
        XCTAssertEqual(node.documentation, "New documentation")
        XCTAssertEqual(node.x, 125)
        XCTAssertEqual(node.y, 240)
        XCTAssertEqual(restored.map.edges.first?.label, "calls")
        XCTAssertEqual(restored.map.edges.first?.from, second)
        try restored.removeNode(second)
        XCTAssertTrue(restored.map.edges.isEmpty)
    }

    func testEditableMapRejectsInvalidConnectionsAndPreservesSavedFileOnFailure() throws {
        let document = StudioMapDocument.newMap()
        let node = try document.addNode(title: "Node", module: "General", documentation: "")
        XCTAssertThrowsError(try document.connect(from: node, to: "missing", label: ""))
        XCTAssertThrowsError(try document.addNode(title: " ", module: "General", documentation: ""))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        let saved = try Data(contentsOf: url)
        XCTAssertThrowsError(try document.save(to: url.appendingPathComponent("invalid")))
        XCTAssertEqual(try Data(contentsOf: url), saved)
        XCTAssertFalse(document.isEdited)
    }

    func testSaveDoesNotOverwriteExternalChanges() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("map.json")
        let copy = directory.appendingPathComponent("copy.json")
        let document = StudioMapDocument.newMap()
        try document.save(to: url)
        _ = try document.addNode(title: "Unsaved", module: "General", documentation: "")
        let external = Data("external changes".utf8)
        try external.write(to: url)
        XCTAssertThrowsError(try document.save(to: url))
        XCTAssertEqual(try Data(contentsOf: url), external)
        XCTAssertTrue(document.isEdited)
        try document.save(to: copy)
        XCTAssertFalse(document.isEdited)
        XCTAssertEqual(try StudioMapDocument.open(at: copy).map.nodes.first?.name, "Unsaved")
    }

    func testCanvasDragAndModuleFilteringPreserveEditedPositions() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Movable", module: "Alpha", documentation: "A node")
        _ = try document.addNode(title: "Other", module: "Beta", documentation: "")
        try document.moveNode(id, to: NSPoint(x: 150, y: 180))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let controller = GraphStudioViewController()
        window.contentViewController = controller
        window.contentView?.layoutSubtreeIfNeeded()
        try controller.openMap(at: url)
        window.contentView?.layoutSubtreeIfNeeded()
        controller.setModuleVisible("Beta", visible: false)
        XCTAssertEqual(controller.canvas.node(for: id)?.position, NSPoint(x: 150, y: 180))
        let node = try XCTUnwrap(controller.canvas.node(for: id))
        let rect = controller.canvas.viewRect(for: node)
        let start = controller.canvas.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let end = NSPoint(x: start.x + 30, y: start.y + 25)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        controller.canvas.mouseDown(with: try event(.leftMouseDown, start))
        controller.canvas.mouseDragged(with: try event(.leftMouseDragged, end))
        controller.canvas.mouseUp(with: try event(.leftMouseUp, end))
        let moved = try XCTUnwrap(controller.canvas.node(for: id)?.position)
        XCTAssertNotEqual(moved, NSPoint(x: 150, y: 180))
        let opened = try XCTUnwrap(controller.document)
        XCTAssertTrue(opened.isEdited)
        try opened.save(to: url)
        let restored = try StudioMapDocument.open(at: url)
        let saved = try XCTUnwrap(restored.map.nodes.first { $0.id == id })
        XCTAssertEqual(try XCTUnwrap(saved.x), moved.x, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(saved.y), moved.y, accuracy: 0.001)
    }

    func testMappingAnySwiftFolderAndDeletingFileNodesDoesNotChangeSources() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Example.swift")
        let code = "func first() { second() }\nfunc second() {}"
        try code.write(to: source, atomically: true, encoding: .utf8)
        let map = try ProjectMapGenerator.generateSwiftDirectory(directory)
        XCTAssertEqual(map.sourceDirectory, directory.path)
        let file = try XCTUnwrap(map.nodes.first { $0.kind == .file })
        let document = try StudioMapDocument.generated(map)
        try document.removeNode(file.id)
        XCTAssertTrue(document.map.nodes.isEmpty)
        XCTAssertTrue(document.map.edges.isEmpty)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), code)
        try document.replaceWithGenerated(ProjectMapGenerator.generateSwiftDirectory(directory))
        XCTAssertEqual(document.map.nodes.count, 3)
    }

    func testClosingAnUnsavedMapHonorsCancelAndDiscard() {
        _ = NSApplication.shared
        let controller = GraphStudioViewController()
        XCTAssertTrue(controller.newMap())
        let document = controller.document
        DispatchQueue.main.async {
            NSApplication.shared.stopModal(withCode: .alertThirdButtonReturn)
        }
        XCTAssertFalse(controller.closeMap())
        XCTAssertTrue(controller.document === document)
        DispatchQueue.main.async {
            NSApplication.shared.stopModal(withCode: .alertSecondButtonReturn)
        }
        XCTAssertTrue(controller.closeMap())
        XCTAssertNil(controller.document)
    }

    func testCreatingNodesAndConnectionsThroughEditorDialogs() throws {
        _ = NSApplication.shared
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        controller.search("old search")
        XCTAssertTrue(controller.newMap())

        func viewsInModal() -> [NSView] {
            var pending = NSApplication.shared.modalWindow?.contentView.map { [$0] } ?? []
            var views: [NSView] = []
            while let view = pending.popLast() {
                views.append(view)
                pending.append(contentsOf: view.subviews)
            }
            return views
        }
        func setAppearance(_ color: NSColor, symbol: String, views: [NSView]) {
            guard let well = views.first(where: { $0.identifier?.rawValue == "customColor" }) as? NSColorWell,
                  let action = well.action,
                  let search = views.first(where: { $0.identifier?.rawValue == "symbolSearch" }) as? NSSearchField,
                  let picker = search.superview as? NodeAppearancePicker else {
                XCTFail("Missing appearance controls")
                return
            }
            well.color = color
            XCTAssertTrue(NSApplication.shared.sendAction(action, to: well.target, from: well))
            search.stringValue = symbol
            picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        }
        func createNode(_ name: String) {
            DispatchQueue.main.async {
                let views = viewsInModal()
                let fields = views.compactMap { $0 as? NSTextField }
                fields.first { $0.placeholderString == "Title" }?.stringValue = name
                fields.first { $0.placeholderString == "Module" }?.stringValue = "Example"
                views.compactMap { $0 as? NSTextView }.first?.string = "Node documentation"
                setAppearance(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), symbol: "star.fill", views: views)
                NSApplication.shared.stopModal(withCode: .alertFirstButtonReturn)
            }
            controller.addNodeAction()
        }
        createNode("First")
        createNode("Second")
        let document = try XCTUnwrap(controller.document)
        XCTAssertEqual(document.map.nodes.map(\.name), ["First", "Second"])
        XCTAssertEqual(controller.filteredNodes.map(\.title), ["First", "Second"])
        XCTAssertEqual(document.map.nodes.last?.colorHex, "#FF0000")
        XCTAssertEqual(controller.canvas.node(for: document.map.nodes[0].id)?.sfSymbolName, "star.fill")
        XCTAssertEqual(controller.inspectedNodeID, document.map.nodes.last?.id)
        XCTAssertTrue(controller.inspectorText.contains("Node documentation"))
        DispatchQueue.main.async {
            let views = viewsInModal()
            setAppearance(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), symbol: "heart.fill", views: views)
            NSApplication.shared.stopModal(withCode: .alertFirstButtonReturn)
        }
        controller.editNodeAction()
        XCTAssertEqual(document.map.nodes.last?.colorHex, "#0000FF")
        XCTAssertEqual(controller.canvas.node(for: document.map.nodes[1].id)?.sfSymbolName, "heart.fill")
        DispatchQueue.main.async {
            let views = viewsInModal()
            let popups = views.compactMap { $0 as? NSPopUpButton }
            XCTAssertEqual(popups.count, 2)
            if popups.count == 2 {
                popups[0].selectItem(at: 0)
                popups[1].selectItem(at: 1)
            }
            views.compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == "Connection label (optional)" }?.stringValue = "connects"
            NSApplication.shared.stopModal(withCode: .alertFirstButtonReturn)
        }
        controller.addConnectionAction()
        XCTAssertEqual(document.map.edges.count, 1)
        XCTAssertEqual(controller.canvas.edges.first?.label, "connects")
    }

    func testRegenerationReplacesEditsOnlyAfterConfirmationAndDoesNotSaveAutomatically() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Example.swift")
        try "func original() {}".write(to: source, atomically: true, encoding: .utf8)
        let initial = try ProjectMapGenerator.generateSwiftDirectory(directory)
        let original = try StudioMapDocument.generated(initial)
        let destination = directory.appendingPathComponent("map.json")
        try original.save(to: destination)
        let savedData = try Data(contentsOf: destination)
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "GraphViewStudioTests.regeneration")!
        // After the analysis the studio asks what to map; keep everything, as before.
        controller.chooseMapSelection = { _, initial in initial }
        try controller.openMap(at: destination)
        let document = try XCTUnwrap(controller.document)
        _ = try document.addNode(title: "Manual", module: "General", documentation: "")
        try "func updated() {}".write(to: source, atomically: true, encoding: .utf8)
        let finished = expectation(description: "Regeneration completes")
        controller.onGenerationStateChanged = { generating in
            if !generating { finished.fulfill() }
        }
        DispatchQueue.main.async {
            NSApplication.shared.stopModal(withCode: .alertFirstButtonReturn)
        }
        controller.regenerateMap()
        wait(for: [finished], timeout: 15)
        XCTAssertTrue(document.map.nodes.contains { $0.name == "updated" })
        XCTAssertFalse(document.map.nodes.contains { $0.name == "Manual" })
        XCTAssertTrue(document.isEdited)
        XCTAssertEqual(try Data(contentsOf: destination), savedData)
    }

    func testReactiveExplorerUpdatesOnlyDependentRules() throws {
        let state = ExplorerGraphState()
        let display = ProjectGraphDisplay(map: try sampleMap())
        let graph = display.graph()
        let nodes = graph.nodes
        let first = try XCTUnwrap(nodes.first { $0.title == "Entry" })
        let second = try XCTUnwrap(nodes.first { $0.title == "Update" })
        let third = try XCTUnwrap(nodes.first { $0.title == "Step" })
        state.replaceGraph(nodes: nodes, edges: graph.edges, modules: graph.modules, project: display)
        _ = state.searchResult
        _ = state.inspector
        _ = state.visibleModules

        let beforeSearch = state.graph.counter(for: .updates)
        state.setQuery("Step")
        _ = state.inspector
        XCTAssertEqual(state.graph.counter(for: .updates), beforeSearch)
        XCTAssertTrue(state.searchResult.nodes.contains { $0.id == third.id })
        let afterSearch = state.graph.counter(for: .updates)
        XCTAssertGreaterThan(afterSearch, beforeSearch)
        state.setQuery("Step")
        _ = state.searchResult
        XCTAssertEqual(state.graph.counter(for: .updates), afterSearch)

        state.select(second.id)
        let inspector = state.inspector
        XCTAssertEqual(inspector.node?.id, second.id)
        XCTAssertTrue(inspector.callers.contains { $0.id == first.id })
        XCTAssertTrue(inspector.callees.contains { $0.id == third.id })
        XCTAssertGreaterThan(state.graph.counter(for: .updates), afterSearch)
        state.setVisibleModules(["Alpha"])
        XCTAssertEqual(state.visibleModules, ["Alpha"])
    }

    func testUIInteractionsUpdateTheAttributeGraph() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        let id = try XCTUnwrap(map.nodes.first { $0.name == "Step" }?.id)
        let graph = controller.graphState.graph
        let before = graph.counter(for: .updates)
        controller.search("Step")
        XCTAssertTrue(controller.filteredNodes.contains { $0.id == id })
        let afterSearch = graph.counter(for: .updates)
        XCTAssertGreaterThan(afterSearch, before)
        controller.canvas.selectNode(id)
        XCTAssertEqual(controller.inspectedNodeID, id)
        XCTAssertTrue(controller.inspectorText.contains("Step"))
        let afterSelection = graph.counter(for: .updates)
        XCTAssertGreaterThan(afterSelection, afterSearch)
        controller.canvas.selectNode(id)
        XCTAssertEqual(graph.counter(for: .updates), afterSelection)
    }

    func testReactiveProjectReplacementKeepsCyclesAsData() throws {
        let path = "Sources/SwiftAttributeGraph/Example.swift"
        let source = """
        /// Original documentation.
        func first() { second() }
        func second() { first() }
        """
        let firstMap = try ProjectMapGenerator.generate(sources: [path: source], project: "Example")
        let secondMap = try ProjectMapGenerator.generate(
            sources: [path: source.replacingOccurrences(of: "Original", with: "Replacement")],
            project: "Example"
        )
        let first = try XCTUnwrap(firstMap.nodes.first { $0.name == "first" })
        let second = try XCTUnwrap(firstMap.nodes.first { $0.name == "second" })
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(firstMap)
        controller.focusNode(first.id)
        XCTAssertEqual(controller.graphState.inspector.projectCallers.map(\.id), [second.id])
        XCTAssertEqual(controller.graphState.inspector.projectCallees.map(\.id), [second.id])
        XCTAssertTrue(controller.inspectorText.contains("Original documentation."))

        try controller.loadProjectMap(secondMap)
        XCTAssertNil(controller.inspectedNodeID)
        controller.focusNode(first.id)
        XCTAssertTrue(controller.inspectorText.contains("Replacement documentation."))
        XCTAssertFalse(controller.inspectorText.contains("Original documentation."))
        XCTAssertTrue(controller.closeMap())
        XCTAssertNil(controller.graphState.inspector.projectNode)
        XCTAssertNil(controller.inspectedNodeID)
    }

    func testSearchMatchesNavigatorAndCanvasForJSONModules() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(sampleMap())
        let node = try XCTUnwrap(controller.canvas.nodes.first)
        controller.search(node.moduleName)
        XCTAssertTrue(controller.filteredNodes.contains { $0.id == node.id })
        XCTAssertTrue(controller.canvas.searchMatches.contains(node.id))
        controller.search("")
        XCTAssertTrue(controller.canvas.searchMatches.isEmpty)
    }

    func testSplitViewAndSelection() throws {
        let controller = GraphStudioViewController()
        let map = try sampleMap()
        let node = try XCTUnwrap(map.nodes.first)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        try controller.loadProjectMap(map)
        window.setContentSize(NSSize(width: 1400, height: 850))
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(controller.splitView.subviews.count, 3)
        XCTAssertGreaterThan(controller.splitView.subviews[0].frame.width, 150)
        XCTAssertGreaterThan(controller.canvas.frame.width, 400)
        XCTAssertGreaterThan(controller.splitView.subviews[2].frame.width, 200)
        controller.viewDidLayout()
        controller.splitView.setPosition(300, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.splitView.subviews[0].frame.width, 300, accuracy: 1)
        controller.splitView.setPosition(1050, ofDividerAt: 1)
        XCTAssertGreaterThan(controller.splitView.subviews[2].frame.width, 300)
        window.setContentSize(NSSize(width: 900, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(controller.splitView.subviews[0].frame.width, 100)
        XCTAssertGreaterThan(controller.canvas.frame.width, 250)
        XCTAssertGreaterThan(controller.splitView.subviews[2].frame.width, 150)
        XCTAssertNil(controller.inspectedNodeID)
        controller.canvas.selectNode(node.id)
        XCTAssertEqual(controller.inspectedNodeID, node.id)
        XCTAssertTrue(controller.inspectorText.contains(node.name))
        controller.canvas.selectNode(nil)
        XCTAssertNil(controller.inspectedNodeID)
    }

    func testFiltersSearchAndMapReplacement() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        let first = try XCTUnwrap(map.nodes.first { $0.name == "Entry" })
        let third = try XCTUnwrap(map.nodes.first { $0.name == "Step" })
        controller.setModuleVisible("Alpha", visible: false)
        XCTAssertFalse(controller.canvas.visibleNodes.contains { $0.moduleName == "Alpha" })
        controller.focusNode(first.id)
        XCTAssertTrue(controller.canvas.visibleModules.contains("Alpha"))
        XCTAssertEqual(controller.inspectedNodeID, first.id)
        controller.search("Step")
        XCTAssertTrue(controller.filteredNodes.contains { $0.id == third.id })
        XCTAssertFalse(controller.filteredNodes.contains { $0.id == first.id })
        try controller.loadProjectMap(StudioMapDocument.newMap().map)
        XCTAssertNil(controller.inspectedNodeID)
        XCTAssertTrue(controller.filteredNodes.isEmpty)
        controller.search("")
        XCTAssertEqual(controller.filteredNodes.count, controller.canvas.nodes.count)
    }

    func testInspectorRelationshipsCanFocusHiddenModule() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        let selected = try XCTUnwrap(map.nodes.first { $0.name == "Update" }?.id)
        controller.canvas.selectNode(selected)
        let caller = try XCTUnwrap(controller.canvas.directCallers(of: selected).first {
            $0.moduleName != controller.canvas.node(for: selected)?.moduleName
        })
        controller.setModuleVisible(caller.moduleName, visible: false)
        var pending = [controller.splitView.subviews[2]]
        var relation: NSButton?
        while let view = pending.popLast() {
            if let button = view as? NSButton, button.identifier?.rawValue == caller.id {
                relation = button
                break
            }
            pending.append(contentsOf: view.subviews)
        }
        try XCTUnwrap(relation).performClick(nil)
        XCTAssertTrue(controller.canvas.visibleModules.contains(caller.moduleName))
        XCTAssertEqual(controller.inspectedNodeID, caller.id)
    }

    func testFunctionDocumentationIgnoresCommentsAndStrings() {
        let source = [
            "/// First line.",
            "/// Second line.",
            "@inlinable",
            "public func calculate(",
            "    value: Int",
            ") -> Int { value }",
            "/*",
            "func commentedOut() {}",
            "*/",
            "let example = \"\"\"",
            "func insideString() {}",
            "\"\"\"",
            "private static func helper() {}",
            "// func anotherComment() {}",
        ].joined(separator: "\n")
        let functions = SourceDocumentation.functions(in: source)
        XCTAssertEqual(functions.map(\.name), ["calculate", "helper"])
        XCTAssertEqual(functions[0].line, 4)
        XCTAssertEqual(functions[0].documentation, "First line.\nSecond line.")
        XCTAssertNil(functions[1].documentation)
    }

    func testSourceDocumentationLoadsRealFileAndReportsErrors() throws {
        let loader = SourceDocumentation()
        let functions = try loader.load(path: "Sources/SwiftAttributeGraph/Attribute/Attribute+ValueAndFlags.swift")
        let function = try XCTUnwrap(functions.first { $0.name == "valueAndFlags" })
        XCTAssertTrue(try XCTUnwrap(function.documentation).contains("The value and its flags"))
        XCTAssertThrowsError(try loader.load(path: "Sources/SwiftAttributeGraph/does-not-exist.swift"))
        XCTAssertThrowsError(try loader.load(path: "../Package.swift"))
    }

    func testInspectorShowsFunctionsForSelectedFile() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        let source = (0..<60).map { "func function\($0)() {}" }.joined(separator: "\n")
        let map = try ProjectMapGenerator.generate(sources: ["Sources/Example.swift": source], project: "Example")
        try controller.loadProjectMap(map)
        controller.canvas.selectNode(try XCTUnwrap(map.nodes.first { $0.kind == .file }?.id))
        XCTAssertEqual(controller.graphState.inspector.functions.count, 60)
        window.contentView?.layoutSubtreeIfNeeded()
        let inspector = controller.splitView.subviews[2]
        let scroll = inspector.subviews.compactMap { $0 as? NSScrollView }.first
        XCTAssertNotNil(scroll)
        XCTAssertGreaterThan(scroll?.documentView?.frame.height ?? 0, scroll?.contentView.bounds.height ?? 0)
    }

    func testInspectorAlignsShortContentAtTopAfterLongContent() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 1100),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 1100))
        let long = (0..<60).map { "func function\($0)() {}" }.joined(separator: "\n")
        let map = try ProjectMapGenerator.generate(sources: [
            "Sources/Long.swift": long, "Sources/Short.swift": "func short() {}"
        ], project: "Example")
        try controller.loadProjectMap(map)
        controller.canvas.selectNode(try XCTUnwrap(map.nodes.first { $0.path == "Sources/Long.swift" && $0.kind == .file }?.id))
        window.contentView?.layoutSubtreeIfNeeded()
        let inspector = controller.splitView.subviews[2]
        let scroll = try XCTUnwrap(inspector.subviews.compactMap { $0 as? NSScrollView }.first)
        let clip = scroll.contentView
        let longDocument = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(longDocument.bounds.height, clip.bounds.height)
        let bottom = clip.isFlipped ? longDocument.bounds.height - clip.bounds.height : 0
        clip.scroll(to: NSPoint(x: 0, y: bottom))
        controller.canvas.selectNode(try XCTUnwrap(map.nodes.first { $0.path == "Sources/Short.swift" && $0.kind == .file }?.id))
        window.contentView?.layoutSubtreeIfNeeded()

        let document = try XCTUnwrap(scroll.documentView)
        let documentRect = clip.convert(document.bounds, from: document)
        XCTAssertLessThan(documentRect.height, clip.bounds.height)
        if clip.isFlipped {
            XCTAssertEqual(documentRect.minY, clip.bounds.minY, accuracy: 1)
        } else {
            XCTAssertEqual(documentRect.maxY, clip.bounds.maxY, accuracy: 1)
        }
    }

    func testProjectMapCapturesFilesFunctionsAndCandidateCalls() throws {
        let sources = [
            "Sources/SwiftAttributeGraph/A.swift": """
            /// Entry point.
            func entry(value: Int) -> Int {
                helper(value)
                missing()
                return value
            }
            func helper(_ value: Int) {}
            """,
            "Sources/SwiftAttributeGraph/B.swift": "func helper(_ value: String) {}",
        ]
        let map = try ProjectMapGenerator.generate(sources: sources, project: "Example")
        try map.validate()
        let entry = try XCTUnwrap(map.nodes.first { $0.name == "entry" })
        XCTAssertEqual(entry.kind, .function)
        XCTAssertEqual(entry.documentation, "Entry point.")
        XCTAssertEqual(entry.inputs.count, 1)
        XCTAssertEqual(entry.output, "Int")
        XCTAssertTrue(entry.unresolvedCalls.contains("missing"))
        let candidates = map.edges.filter { $0.from == entry.id && $0.kind == .candidateCall }
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(map.edges.filter { $0.kind == .contains }.count, 3)
        let data = try JSONEncoder().encode(map)
        XCTAssertEqual(try JSONDecoder().decode(ProjectMap.self, from: data), map)
    }

    func testProjectMapRejectsInvalidEdges() {
        let map = ProjectMap(version: 1, project: "Example", nodes: [], edges: [
            .init(from: "missing", to: "other", kind: .candidateCall)
        ])
        XCTAssertThrowsError(try map.validate())
        XCTAssertThrowsError(try ProjectMapGenerator.generate(
            sources: ["Sources/SwiftAttributeGraph/Broken.swift": "func broken("], project: "Example"
        ))
    }

    func testProjectMapCanBeOpenedAndNavigatedWithoutSourceFiles() throws {
        let map = try ProjectMapGenerator.generate(sources: [
            "Sources/SwiftAttributeGraph/Example.swift": """
            /// An example function.
            func entry() { helper() }
            func helper() {}
            """
        ], project: "Example")
        let restored = try JSONDecoder().decode(ProjectMap.self, from: JSONEncoder().encode(map))
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(restored)
        let file = try XCTUnwrap(restored.nodes.first { $0.kind == .file })
        let entry = try XCTUnwrap(restored.nodes.first { $0.name == "entry" })
        let helper = try XCTUnwrap(restored.nodes.first { $0.name == "helper" })
        controller.canvas.selectNode(file.id)
        var pending = [controller.splitView.subviews[2]]
        var entryButton: NSButton?
        while let view = pending.popLast() {
            if let button = view as? NSButton, button.identifier?.rawValue == entry.id {
                entryButton = button
                break
            }
            pending.append(contentsOf: view.subviews)
        }
        try XCTUnwrap(entryButton).performClick(nil)
        XCTAssertEqual(controller.inspectedNodeID, entry.id)
        XCTAssertTrue(controller.inspectorText.contains("An example function."))
        XCTAssertNotNil(controller.canvas.node(for: helper.id))
        XCTAssertTrue(controller.canvas.edges.contains { $0.from == entry.id && $0.to == helper.id })
        XCTAssertTrue(controller.closeMap())
        XCTAssertTrue(controller.canvas.nodes.isEmpty)
    }

    func testGenerateSwiftAttributeGraphProject() throws {
        let root = SourceDocumentation().root
        let map = try ProjectMapGenerator.generate(root: root)
        XCTAssertGreaterThan(map.nodes.filter { $0.kind == .file }.count, 100)
        XCTAssertGreaterThan(map.nodes.filter { $0.kind == .function }.count, 100)
        XCTAssertGreaterThan(map.edges.filter { $0.kind == .candidateCall }.count, 100)
        try map.validate()
        let restored = try JSONDecoder().decode(ProjectMap.self, from: JSONEncoder().encode(map))
        let display = ProjectGraphDisplay(map: restored)
        let fileGraph = display.graph()
        XCTAssertEqual(fileGraph.nodes.count, map.nodes.filter { $0.kind == .file }.count)
        let function = try XCTUnwrap(map.nodes.first { $0.name == "cancelUpdate" && $0.kind == .function })
        let functionGraph = display.graph(focusing: function.id)
        XCTAssertTrue(functionGraph.nodes.contains { $0.id == function.id })
        XCTAssertTrue(functionGraph.edges.contains { $0.to == function.id && $0.label == "contains" })
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(restored)
        let file = try XCTUnwrap(map.nodes.first { $0.kind == .file && $0.path == function.path })
        // A file lists what it declares at the top; the method is one level down, in its extension.
        controller.focusNode(file.id)
        let owner = try XCTUnwrap(controller.graphState.inspector.functions.first { candidate in
            restored.edges.contains { $0.from == candidate.id && $0.to == function.id }
        })
        controller.focusNode(owner.id)
        XCTAssertTrue(controller.graphState.inspector.functions.contains { $0.id == function.id })
        controller.focusNode(function.id)
        XCTAssertEqual(controller.inspectedNodeID, function.id)
        XCTAssertEqual(controller.graphState.inspector.projectNode?.name, "cancelUpdate")
    }

    func testGenerateMapAcceptsProjectWorkspaceAndSourceFolders() throws {
        let project = SourceDocumentation().root.standardizedFileURL
        let workspace = project.deletingLastPathComponent()
        let sources = project.appendingPathComponent("Sources", isDirectory: true)
        let module = sources.appendingPathComponent("SwiftAttributeGraph", isDirectory: true)
        for folder in [project, workspace, sources, module] {
            XCTAssertEqual(try ProjectMapGenerator.sourceDirectory(root: folder).standardizedFileURL, module.standardizedFileURL)
        }
    }

    func testGenerateMapExplainsInvalidSourceFolder() {
        let folder = SourceDocumentation().root.appendingPathComponent("missing-folder", isDirectory: true)
        XCTAssertThrowsError(try ProjectMapGenerator.generate(root: folder)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Sources/SwiftAttributeGraph"))
            XCTAssertTrue(error.localizedDescription.contains(folder.standardizedFileURL.path))
        }
    }

    func testGenerateMapWritesJSONAndPreservesItOnFailure() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let sources = temporary.appendingPathComponent("Sources/SwiftAttributeGraph", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try "func example() {}".write(to: sources.appendingPathComponent("Example.swift"), atomically: true, encoding: .utf8)
        let output = temporary.appendingPathComponent("map.json")
        let map = try ProjectMapGenerator.generate(root: sources, output: output)
        let saved = try Data(contentsOf: output)
        XCTAssertEqual(try JSONDecoder().decode(ProjectMap.self, from: saved), map)
        XCTAssertThrowsError(try ProjectMapGenerator.generate(root: temporary.appendingPathComponent("missing"), output: output))
        XCTAssertEqual(try Data(contentsOf: output), saved)
    }

    func testRecentMapsPersistAndMoveReopenedFileToTop() throws {
        let suite = "GraphViewStudioTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = URL(fileURLWithPath: "/tmp/first.json")
        let second = URL(fileURLWithPath: "/tmp/second.json")
        let history = RecentMapsStore(defaults: defaults)
        history.record(first)
        history.record(second)
        history.record(first)
        XCTAssertEqual(RecentMapsStore(defaults: defaults).urls, [first, second])
        history.remove(first)
        XCTAssertEqual(RecentMapsStore(defaults: defaults).urls, [second])
    }

    func testOpeningMapNotifiesOnlyAfterSuccessfulValidation() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let map = try ProjectMapGenerator.generate(sources: [
            "Sources/SwiftAttributeGraph/Example.swift": "func example() {}"
        ], project: "Example")
        let url = temporary.appendingPathComponent("example.json")
        try JSONEncoder().encode(map).write(to: url)
        let controller = GraphStudioViewController()
        var opened: [URL] = []
        controller.onMapOpened = { opened.append($0) }
        try controller.openMap(at: url)
        XCTAssertEqual(opened, [url])
        XCTAssertEqual(controller.canvas.nodes.count, map.nodes.count)
        XCTAssertThrowsError(try controller.openMap(at: temporary.appendingPathComponent("missing.json")))
        XCTAssertEqual(opened, [url])
        XCTAssertEqual(controller.canvas.nodes.count, map.nodes.count)
    }

    func testWelcomeShowsRecentMapsAndForwardsSelection() throws {
        let suite = "GraphViewStudioTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = RecentMapsStore(defaults: defaults)
        let url = URL(fileURLWithPath: "/tmp/example.json")
        history.record(url)
        let welcome = WelcomeViewController(history: history)
        var selected: URL?
        welcome.onOpenRecent = { selected = $0 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = welcome
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(welcome.recentURLs, [url])
        var pending = [welcome.view]
        var table: NSTableView?
        var openButton: NSButton?
        while let view = pending.popLast() {
            if let recentTable = view as? NSTableView { table = recentTable }
            if let button = view as? NSButton, button.title == "Open Selected" { openButton = button }
            pending.append(contentsOf: view.subviews)
        }
        let recentTable = try XCTUnwrap(table)
        let open = try XCTUnwrap(openButton)
        XCTAssertGreaterThan(recentTable.enclosingScrollView?.frame.height ?? 0, 200)
        recentTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(open.isEnabled)
        open.performClick(nil)
        XCTAssertEqual(selected, url)
        welcome.setGenerating(true)
        XCTAssertFalse(open.isEnabled)
        welcome.setGenerating(false)
        XCTAssertTrue(open.isEnabled)
    }
}
