import AppKit
import XCTest
@testable import GraphViewStudio

/// Full-window canvas: collapsible side panels, the ⌘K command palette, the floating detail card and the graph
/// options popover.
@MainActor
final class WorkspaceTests: XCTestCase {
    private func sampleMap() throws -> ProjectMap {
        let document = StudioMapDocument.newMap()
        let first = try document.addNode(title: "Entry", module: "Alpha", documentation: "First node")
        let second = try document.addNode(title: "Update", module: "Beta", documentation: "Second node")
        let third = try document.addNode(title: "Step", module: "Beta", documentation: "Third node")
        try document.connect(from: first, to: second, label: "calls")
        try document.connect(from: second, to: third, label: "calls")
        return document.map
    }

    private func freshDefaults() -> UserDefaults {
        let name = "GraphViewStudioTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return defaults
    }

    private func makeStudio(defaults: UserDefaults? = nil, width: CGFloat = 1400) throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = defaults ?? freshDefaults()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 850))
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        try controller.loadProjectMap(sampleMap())
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func node(_ id: String, module: String, kind: String = "Function", path: String = "") -> CallMapNode {
        CallMapNode(id: id, title: id, subtitle: kind, layer: .publicAPI, moduleName: module, filePath: path,
                    perfBadge: "", summary: "", position: .zero, defaultPosition: .zero)
    }

    // MARK: Side panels

    func testCanvasFillsTheWindowAndSidePanelsToggleAndPersist() throws {
        let defaults = freshDefaults()
        let (controller, window) = try makeStudio(defaults: defaults)
        XCTAssertFalse(controller.isNavigationVisible)
        XCTAssertFalse(controller.isDetailsVisible)
        XCTAssertTrue(controller.splitView.subviews[0].isHidden)
        XCTAssertTrue(controller.splitView.subviews[2].isHidden)
        XCTAssertEqual(controller.splitView.subviews[1].frame.width, window.contentView!.bounds.width, accuracy: 3)

        controller.setNavigationVisible(true, animated: false, persist: true)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.isNavigationVisible)
        XCTAssertFalse(controller.splitView.subviews[0].isHidden)
        XCTAssertGreaterThan(controller.splitView.subviews[0].frame.width, 200)
        XCTAssertTrue(defaults.bool(forKey: GraphStudioViewController.navigationVisibleKey))

        controller.toggleDetails(nil)
        controller.finishPanelAnimations()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.isDetailsVisible)
        XCTAssertGreaterThan(controller.splitView.subviews[2].frame.width, 200)
        XCTAssertTrue(defaults.bool(forKey: GraphStudioViewController.detailsVisibleKey))

        // A new window remembers the choice.
        let (restored, _) = try makeStudio(defaults: defaults)
        XCTAssertTrue(restored.isNavigationVisible)
        XCTAssertTrue(restored.isDetailsVisible)

        controller.toggleNavigation(nil)
        controller.finishPanelAnimations()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.isNavigationVisible)
        XCTAssertTrue(controller.splitView.subviews[0].isHidden)
        XCTAssertFalse(defaults.bool(forKey: GraphStudioViewController.navigationVisibleKey))
    }

    func testPanelsLineUpWithTheSplitViewEdgesInANarrowWindow() throws {
        // At the minimum width both panels shrink to leave the graph room; the frames must stay whole points that
        // start at 0 and end at the split view's width, or NSSplitView logs “inconsistent state” and redraws more.
        for width: CGFloat in [900, 1013, 1400] {
            let (controller, window) = try makeStudio(width: width)
            controller.setNavigationVisible(true, animated: false, persist: false)
            controller.setDetailsVisible(true, animated: false, persist: false)
            window.contentView?.layoutSubtreeIfNeeded()
            let frames = controller.splitView.subviews.map(\.frame)
            XCTAssertEqual(frames[0].minX, 0, "width \(width)")
            XCTAssertEqual(frames[2].maxX, controller.splitView.bounds.width, "width \(width)")
            XCTAssertLessThan(frames[0].maxX, frames[1].minX, "width \(width)")
            XCTAssertLessThan(frames[1].maxX, frames[2].minX, "width \(width)")
            for frame in frames {
                XCTAssertEqual(frame.minX, frame.minX.rounded(), "width \(width): \(frames)")
                XCTAssertEqual(frame.width, frame.width.rounded(), "width \(width): \(frames)")
            }
        }
    }

    func testSearchingFromTheSidebarRevealsNavigation() throws {
        let (controller, window) = try makeStudio()
        controller.focusSearch()
        controller.finishPanelAnimations()
        XCTAssertTrue(controller.isNavigationVisible)
        XCTAssertTrue(window.firstResponder is NSTextView)
    }

    // MARK: Panel dividers

    /// The brightness of one column of the split view, sampled halfway down.
    private func columnBrightness(_ controller: GraphStudioViewController, x: Int) throws -> CGFloat {
        let split = controller.splitView
        split.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(split.bitmapImageRepForCachingDisplay(in: split.bounds))
        split.cacheDisplay(in: split.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / split.bounds.width
        let color = try XCTUnwrap(rep.colorAt(x: Int(CGFloat(x) * scale), y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    func testPanelsFloatWithoutDividersAndLeaveNothingBehind() throws {
        let look = StudioTheme.preference
        defer { StudioTheme.choose(look, persist: false) }
        StudioTheme.choose(.dark, persist: false)
        let (controller, window) = try makeStudio()
        controller.setViewMode(.canvas)
        XCTAssertEqual(controller.splitView.dividerColor, StudioTheme.canvas, "The panels are cards over the canvas: no line beside them")

        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        window.contentView?.layoutSubtreeIfNeeded()
        let leftEdge = Int(controller.splitView.subviews[0].frame.maxX)
        let rightEdge = Int(controller.splitView.subviews[2].frame.minX) - 1
        let divider = try columnBrightness(controller, x: leftEdge)

        controller.setNavigationVisible(false, animated: false, persist: false)
        controller.setDetailsVisible(false, animated: false, persist: false)
        window.contentView?.layoutSubtreeIfNeeded()
        let width = Int(controller.splitView.bounds.width)
        // An empty canvas, so module outlines do not tint the columns sampled.
        controller.canvas.setVisibleModules([], refit: false)
        let canvas = try columnBrightness(controller, x: width / 2)
        XCTAssertEqual(divider, canvas, accuracy: 0.03)
        // Where the dividers stood, and the edges, now show the canvas.
        for x in [0, 1, leftEdge - 1, leftEdge, leftEdge + 1, rightEdge - 1, rightEdge, rightEdge + 1, width - 2, width - 1] {
            XCTAssertEqual(try columnBrightness(controller, x: x), canvas, accuracy: 0.03, "No divider is left at x \(x) once its panel is hidden")
        }
    }

    func testPanelScrollersFloatAndKeepClearOfTheContent() throws {
        let (controller, window) = try makeStudio()
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        window.contentView?.layoutSubtreeIfNeeded()
        for panel in [controller.splitView.subviews[0], controller.splitView.subviews[2]] {
            let scrolls = descendants(of: panel).compactMap { $0 as? NSScrollView }
            XCTAssertFalse(scrolls.isEmpty)
            for scroll in scrolls {
                XCTAssertTrue(scroll is StudioScrollView, "\(scroll) uses the floating scroller")
                scroll.scrollerStyle = .legacy  // what "Show scroll bars: Always" asks for
                XCTAssertEqual(scroll.scrollerStyle, .overlay, "No track behind the scroller")
            }
        }
        // The details content stops short of the scroller's lane.
        let inspector = controller.splitView.subviews[2]
        let edit = try XCTUnwrap(descendants(of: inspector).first { ($0 as? NSButton)?.title == "Edit Node…" }
                                 ?? descendants(of: inspector).first { $0 is NSTextField })
        let frame = edit.convert(edit.bounds, to: inspector)
        XCTAssertLessThanOrEqual(frame.maxX, inspector.bounds.maxX - 12)

        // The floating card's scroller starts below its close button.
        let card = NodeDetailCard(frame: NSRect(x: 0, y: 0, width: NodeDetailCard.width, height: 400))
        let cardScroll = try XCTUnwrap(descendants(of: card).compactMap { $0 as? StudioScrollView }.first)
        let close = try XCTUnwrap(descendants(of: card).first { $0.accessibilityLabel() == "Close details" })
        card.layoutSubtreeIfNeeded()
        let closeBottom = card.bounds.maxY - close.frame.minY  // distance from the card's top
        let scrollTop = card.bounds.maxY - cardScroll.frame.maxY
        XCTAssertGreaterThanOrEqual(scrollTop + cardScroll.scrollerInsets.top, closeBottom)
    }

    // MARK: Sidebar and appearance controls

    private func descendants(of root: NSView) -> [NSView] {
        var found: [NSView] = []
        var pending = [root]
        while let view = pending.popLast() {
            found.append(view)
            pending.append(contentsOf: view.subviews)
        }
        return found
    }

    func testSidebarHasNoQuickActionsAndThePaletteKeepsThem() throws {
        let (controller, _) = try makeStudio()
        controller.onShowWelcome = {}
        let titles = descendants(of: controller.splitView.subviews[0]).compactMap { ($0 as? NSTextField)?.stringValue }
            + descendants(of: controller.splitView.subviews[0]).compactMap { ($0 as? NSButton)?.title }
        for removed in ["Quick Actions", "QUICK ACTIONS", "Open Map…", "Generate Map…", "All Map Files", "Welcome"] {
            XCTAssertFalse(titles.contains(removed), "\(removed) is still in the sidebar")
        }
        controller.showCommandPalette()
        let ids = Set(controller.commandPalette.items.map(\.id))
        for id in ["action:project.open", "action:project.generate", "action:project.files", "action:project.welcome"] {
            XCTAssertTrue(ids.contains(id), "\(id) is missing from the palette")
        }
        controller.commandPalette.setQuery("All Map Files")
        XCTAssertEqual(controller.commandPalette.items.first?.id, "action:project.files")
        XCTAssertTrue(controller.commandPalette.handle(#selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(controller.isCommandPaletteVisible)
    }

    func testAppearanceControlsAreFlatAndMarkTheSelection() throws {
        let document = StudioMapDocument.newMap()
        let id = try document.addNode(title: "Node", module: "General", documentation: "",
                                      colorHex: "#2ECC71", symbolName: "bolt.fill")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        let controller = GraphStudioViewController()
        controller.preferences = freshDefaults()
        controller.forceGraph.animates = false
        try controller.openMap(at: url)
        controller.setDetailsVisible(true, animated: false, persist: false)
        controller.canvas.selectNode(id)
        let views = descendants(of: controller.splitView.subviews[2])
        let symbols = views.compactMap { $0 as? AppearanceSymbolButton }
        let swatches = views.compactMap { $0 as? AppearanceColorSwatch }
        XCTAssertEqual(symbols.count, NodeAppearance.presetSymbols.flatMap { $0 }.count)
        XCTAssertEqual(swatches.count, NodeAppearance.presetColors.count)
        XCTAssertTrue(symbols.allSatisfy { !$0.isBordered })
        XCTAssertEqual(symbols.filter(\.isSelected).map { $0.identifier?.rawValue }, ["symbol:bolt.fill"])
        XCTAssertEqual(swatches.filter(\.isSelected).map { $0.identifier?.rawValue }, ["color:#2ECC71"])
        XCTAssertTrue(views.contains { ($0 as? NSTextField)?.stringValue == "Emerald Green (#2ECC71)" })
        XCTAssertNotNil(views.first { $0.identifier?.rawValue == "customColor" } as? NSColorWell)

        let picker = NodeAppearancePicker(colorHex: "#E74C3C", symbolName: "link", defaultColor: .gray)
        let pickerViews = descendants(of: picker)
        let pickerSymbols = pickerViews.compactMap { $0 as? AppearanceSymbolButton }
        XCTAssertTrue(pickerSymbols.allSatisfy { !$0.isBordered })
        XCTAssertEqual(pickerSymbols.filter(\.isSelected).map { $0.identifier?.rawValue }, ["symbol:link"])
        XCTAssertEqual(pickerViews.compactMap { $0 as? AppearanceColorSwatch }.filter(\.isSelected).map { $0.identifier?.rawValue },
                       ["color:#E74C3C"])
        XCTAssertTrue(pickerViews.contains { ($0 as? NSTextField)?.stringValue == "Red (#E74C3C)" })
    }

    // MARK: Command palette

    func testPaletteSearchUsesFieldSyntaxAndFindsActions() {
        let nodes = [node("update", module: "Graph", path: "Sources/Update.swift"),
                     node("Updater.swift", module: "Graph", kind: "File"),
                     node("render", module: "View")]
        var ran = false
        let actions = [CommandPaletteAction(id: "view.groups", title: "Show Groups View", subtitle: "View", symbol: "circle.grid.2x2",
                                            keywords: ["clusters"]) { ran = true },
                       CommandPaletteAction(id: "toggle.labels", title: "Hide Labels", subtitle: "Filter", symbol: "textformat",
                                            keywords: []) {}]
        let functions = CommandPaletteSearch.results(query: "kind:function upd", nodes: nodes, actions: actions)
        XCTAssertEqual(functions.map(\.id), ["node:update"])

        let module = CommandPaletteSearch.results(query: "module:graph", nodes: nodes, actions: actions)
        XCTAssertEqual(Set(module.map(\.id)), ["node:update", "node:Updater.swift"])

        let byKeyword = CommandPaletteSearch.results(query: "clusters", nodes: nodes, actions: actions)
        XCTAssertEqual(byKeyword.first?.id, "action:view.groups")
        byKeyword.first?.perform()
        XCTAssertTrue(ran)

        let everything = CommandPaletteSearch.results(query: "", nodes: nodes, actions: actions)
        XCTAssertEqual(everything.prefix(2).map(\.id), ["action:view.groups", "action:toggle.labels"])

        // Plain terms prefer title prefixes over matches elsewhere.
        let ranked = CommandPaletteSearch.results(query: "upd", nodes: nodes, actions: actions)
        XCTAssertEqual(ranked.first?.id, "node:update")
    }

    func testPaletteIsKeyboardDrivenAndSelectsNodesAndRunsActions() throws {
        let (controller, window) = try makeStudio()
        let update = try XCTUnwrap(controller.canvas.nodes.first { $0.title == "Update" })
        controller.showCommandPalette()
        let palette = controller.commandPalette
        XCTAssertTrue(controller.isCommandPaletteVisible)
        XCTAssertTrue(window.firstResponder is NSTextView, "The palette field takes the keyboard")
        XCTAssertFalse(palette.items.isEmpty)

        palette.setQuery("name:Update")
        XCTAssertEqual(palette.items.first?.id, "node:\(update.id)")
        XCTAssertEqual(palette.selectedIndex, 0)
        XCTAssertTrue(palette.handle(#selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(controller.isCommandPaletteVisible)
        XCTAssertEqual(controller.inspectedNodeID, update.id)
        XCTAssertEqual(controller.forceGraph.model.selectedID, update.id)

        controller.showCommandPalette()
        palette.setQuery("3D")
        let index = try XCTUnwrap(palette.items.firstIndex { $0.id == "action:view.threeD" })
        for _ in 0..<index { XCTAssertTrue(palette.handle(#selector(NSResponder.moveDown(_:)))) }
        XCTAssertEqual(palette.selectedIndex, index)
        XCTAssertTrue(palette.handle(#selector(NSResponder.moveUp(_:))) || index == 0)
        if index > 0 { XCTAssertTrue(palette.handle(#selector(NSResponder.moveDown(_:)))) }
        XCTAssertTrue(palette.handle(#selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(controller.viewMode, .threeD)

        controller.showCommandPalette()
        palette.setQuery("hide labels")
        XCTAssertTrue(palette.handle(#selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(controller.forceGraph.model.filters.showLabels)

        controller.showCommandPalette()
        palette.setQuery("navigation")
        XCTAssertTrue(palette.handle(#selector(NSResponder.insertNewline(_:))))
        controller.finishPanelAnimations()
        XCTAssertTrue(controller.isNavigationVisible)

        controller.showCommandPalette()
        XCTAssertTrue(palette.handle(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(controller.isCommandPaletteVisible)
    }

    // MARK: Detail card

    func testDetailCardPlacementDocksTopTrailingAtFullHeight() {
        let bounds = NSRect(x: 40, y: 20, width: 1000, height: 700)
        let margin = NodeDetailCardPlacement.margin
        let up = NodeDetailCardPlacement.docked(width: 300, in: bounds, flipped: false)
        XCTAssertEqual(up, NSRect(x: bounds.maxX - margin - 300, y: bounds.minY + margin, width: 300,
                                  height: bounds.height - margin * 2))
        let down = NodeDetailCardPlacement.docked(width: 300, in: bounds, flipped: true)
        XCTAssertEqual(down, up, "Full height is the same rectangle either way")
        let narrow = NodeDetailCardPlacement.docked(width: 300, in: NSRect(x: 0, y: 0, width: 200, height: 100), flipped: false)
        XCTAssertEqual(narrow.width, 200 - margin * 2, "A narrow area shrinks the card instead of overflowing")
        XCTAssertEqual(narrow.height, 100 - margin * 2)
    }

    func testDetailCardStaysDockedWhileTheGraphMovesAndFollowsTheWindowSize() throws {
        let (controller, window) = try makeStudio()
        let update = try XCTUnwrap(controller.canvas.nodes.first { $0.title == "Update" })
        controller.forceGraph.setZoom(1)
        controller.forceGraph.centerOn(update.id)
        controller.forceGraph.onNodeSelected?(update.id)
        XCTAssertTrue(controller.isDetailCardVisible)
        func docked() -> NSRect {
            let area = controller.forceGraph.convert(controller.forceGraph.bounds, to: controller.view)
            return NodeDetailCardPlacement.docked(width: NodeDetailCard.width, in: area, flipped: controller.view.isFlipped)
        }
        XCTAssertEqual(controller.detailCard.frame, docked())
        let before = controller.detailCard.frame

        controller.forceGraph.pan(by: NSPoint(x: -40, y: 10))
        XCTAssertEqual(controller.detailCard.frame, before, "Panning leaves the card in place")
        let index = try XCTUnwrap(controller.forceGraph.topology.indexByID[update.id])
        let world = controller.forceGraph.simulation.position(index)
        controller.forceGraph.simulation.pin(index, at: CGPoint(x: world.x + 25, y: world.y - 15))
        controller.forceGraph.advanceFrame()
        XCTAssertEqual(controller.detailCard.frame, before, "So does the simulation")
        controller.forceGraph.simulation.unpin(index)

        window.setContentSize(NSSize(width: 1400, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.detailCard.frame, docked(), "The card keeps the full height of a resized window")
        XCTAssertLessThan(controller.detailCard.frame.height, before.height)
    }

    func testFitLeavesTheDockedDetailCardClear() throws {
        let (controller, _) = try makeStudio()
        let update = try XCTUnwrap(controller.canvas.nodes.first { $0.title == "Update" })
        controller.forceGraph.onNodeSelected?(update.id)
        XCTAssertTrue(controller.isDetailCardVisible)
        func cardLeft(in surface: NSView) -> CGFloat {
            surface.convert(controller.detailCard.frame, from: controller.view).minX
        }
        controller.forceGraph.fitAll()
        for node in controller.canvas.nodes {
            let point = try XCTUnwrap(controller.forceGraph.viewPoint(forNode: node.id))
            XCTAssertLessThan(point.x, cardLeft(in: controller.forceGraph), "\(node.id) is under the card")
        }

        controller.setViewMode(.memory)
        controller.memoryGraph.depthSlider.integerValue = MemoryGraphView.allDepthStep
        _ = NSApplication.shared.sendAction(try XCTUnwrap(controller.memoryGraph.depthSlider.action),
                                            to: controller.memoryGraph.depthSlider.target, from: controller.memoryGraph.depthSlider)
        XCTAssertTrue(controller.isDetailCardVisible)
        controller.memoryGraph.fitAll()
        let shown = controller.memoryGraph.model.layout.columns.flatMap(\.ids)
        XCTAssertGreaterThan(shown.count, 1)
        for id in shown {
            let point = try XCTUnwrap(controller.memoryGraph.viewPoint(forNode: id))
            XCTAssertLessThan(point.x, cardLeft(in: controller.memoryGraph), "\(id) is under the card")
        }

        // Without the card, Fit uses the whole width again.
        controller.detailCard.onClose?()
        XCTAssertFalse(controller.isDetailCardVisible)
        XCTAssertEqual(controller.memoryGraph.trailingInset, 0)
        XCTAssertEqual(controller.forceGraph.trailingInset, 0)
    }

    func testDetailCardFollowsSelectionAndClosesWithEscapeOrEmptyClick() throws {
        let (controller, _) = try makeStudio()
        let update = try XCTUnwrap(controller.canvas.nodes.first { $0.title == "Update" })
        XCTAssertFalse(controller.isDetailCardVisible)

        controller.forceGraph.onNodeSelected?(update.id)
        XCTAssertTrue(controller.isDetailCardVisible)
        XCTAssertTrue(controller.detailCard.text.contains("Update"), controller.detailCard.text)
        XCTAssertTrue(controller.detailCard.text.contains("Second node"))
        let card = controller.detailCard.frame
        XCTAssertTrue(controller.splitView.subviews[1].convert(controller.splitView.subviews[1].bounds, to: controller.view).contains(card))

        controller.cancelOperation(nil)
        XCTAssertFalse(controller.isDetailCardVisible)
        XCTAssertEqual(controller.inspectedNodeID, update.id, "Escape only closes the card")

        let entry = try XCTUnwrap(controller.canvas.nodes.first { $0.title == "Entry" })
        controller.forceGraph.onNodeSelected?(entry.id)
        XCTAssertTrue(controller.isDetailCardVisible)
        controller.forceGraph.onNodeSelected?(nil)
        XCTAssertFalse(controller.isDetailCardVisible)

        // With the details panel open the card is redundant.
        controller.setDetailsVisible(true, animated: false, persist: false)
        controller.forceGraph.onNodeSelected?(entry.id)
        XCTAssertFalse(controller.isDetailCardVisible)
    }

    // MARK: Graph options popover

    func testGraphOptionsDriveFiltersSettingsAndGroups() throws {
        let (controller, _) = try makeStudio()
        let options = controller.graphOptions
        options.loadView()
        options.refresh()
        let functions = try XCTUnwrap(options.checkbox(titled: "Functions"))
        XCTAssertEqual(functions.state, .on)
        functions.performClick(nil)
        XCTAssertFalse(controller.forceGraph.model.filters.showFunctions)
        let arrows = try XCTUnwrap(options.checkbox(titled: "Arrows"))
        arrows.performClick(nil)
        XCTAssertTrue(controller.forceGraph.model.filters.showArrows)

        let repel = try XCTUnwrap(options.slider(titled: "Repel force"))
        repel.doubleValue = 0.9
        _ = repel.sendAction(repel.action, to: repel.target)
        XCTAssertEqual(controller.forceGraph.model.settings.repelForce, 0.9, accuracy: 1e-9)

        let beta = try XCTUnwrap(options.groupRow(named: "Beta"))
        beta.performClick(nil)
        XCTAssertTrue(controller.forceGraph.model.hiddenGroups.contains("Beta"))

        options.resetSettings(nil)
        XCTAssertEqual(controller.forceGraph.model.settings, ForceGraphSettings(separateGroups: controller.forceGraph.model.settings.separateGroups))
        XCTAssertEqual(repel.doubleValue, ForceGraphSettings().repelForce, accuracy: 1e-9)

        // The palette and the popover agree on the filter state.
        controller.forceGraph.setFilter(\.showFunctions, to: true)
        options.refresh()
        XCTAssertEqual(try XCTUnwrap(options.checkbox(titled: "Functions")).state, .on)
        XCTAssertNotNil(controller.graphOptionsButton.action)
        let overlayTitles = controller.forceGraph.subviews.compactMap { ($0 as? ForceGraphPanel)?.accessibilityLabel() }
        XCTAssertFalse(overlayTitles.contains("Filters"), "Filters now live in the popover only")
        XCTAssertFalse(overlayTitles.contains("Graph Settings"))
    }

    // MARK: Hidden groups

    func testHiddenGroupsHaveOneSourceForPopoverAndSidebar() throws {
        let (controller, _) = try makeStudio()
        let options = controller.graphOptions
        options.loadView()
        options.refresh()

        // Popover → sidebar, canvas and explorer state.
        try XCTUnwrap(options.groupRow(named: "Beta")).performClick(nil)
        XCTAssertFalse(controller.graphState.visibleModules.contains("Beta"))
        XCTAssertFalse(controller.canvas.visibleModules.contains("Beta"))
        XCTAssertTrue(controller.forceGraph.model.hiddenGroups.contains("Beta"))

        // Sidebar → popover and force graph, without undoing what the popover hid.
        controller.setModuleVisible("Alpha", visible: false)
        options.refresh()
        XCTAssertEqual(controller.forceGraph.model.hiddenGroups, ["Alpha", "Beta"])
        XCTAssertEqual(try XCTUnwrap(options.groupRow(named: "Alpha")).isOn, false)
        XCTAssertEqual(try XCTUnwrap(options.groupRow(named: "Beta")).isOn, false)
        XCTAssertTrue(controller.graphState.visibleModules.isEmpty)

        // Showing it again from the other side.
        controller.setModuleVisible("Beta", visible: true)
        options.refresh()
        XCTAssertEqual(controller.forceGraph.model.hiddenGroups, ["Alpha"])
        XCTAssertEqual(try XCTUnwrap(options.groupRow(named: "Beta")).isOn, true)
        try XCTUnwrap(options.groupRow(named: "Alpha")).performClick(nil)
        XCTAssertEqual(controller.graphState.visibleModules, ["Alpha", "Beta"])
        XCTAssertTrue(controller.forceGraph.model.hiddenGroups.isEmpty)
    }
}
