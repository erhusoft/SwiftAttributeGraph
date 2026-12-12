import AppKit
import XCTest
@testable import GraphViewStudio

/// The window's arrangement: the views centered in the title bar, the tools in a bar floating over the bottom of the
/// graph, and the side panels as separate rounded cards.
@MainActor
final class WorkspaceLayoutTests: XCTestCase {
    private func makeStudio(width: CGFloat = 1400) throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "WorkspaceLayoutTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 850),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = controller
        window.addTitlebarAccessoryViewController(controller.titleAccessory)
        controller.useExpandedTitlebar(in: window)
        window.setContentSize(NSSize(width: width, height: 850))
        controller.forceGraph.animates = false
        let source = """
        import SwiftUI
        struct HomeScreen: View { var body: some View { Button("Go") { open() } } }
        func open() {}
        """
        try controller.loadProjectMap(try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Home.swift": source], project: "App"))
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func descendants(of root: NSView) -> [NSView] {
        var found: [NSView] = []
        var pending = [root]
        while let view = pending.popLast() {
            found.append(view)
            pending.append(contentsOf: view.subviews)
        }
        return found
    }

    private func toolTips(in root: NSView) -> Set<String> {
        Set(descendants(of: root).filter { !$0.isHiddenOrHasHiddenAncestor }.compactMap { ($0 as? NSButton)?.toolTip })
    }

    func testTheViewsAreCenteredInTheTitleBar() throws {
        let (controller, window) = try makeStudio()
        let toolbar = try XCTUnwrap(window.toolbar)
        let item = try XCTUnwrap(toolbar.items.first { $0.view === controller.modeSwitcher })
        XCTAssertTrue(toolbar.centeredItemIdentifiers.contains(item.itemIdentifier))
        XCTAssertTrue(toolbar.items.contains { $0.view === controller.leadingControls })
        XCTAssertTrue(toolbar.items.contains { $0.view === controller.titlebarControls })
        XCTAssertTrue(toolTips(in: controller.leadingControls).contains("Open map…"))
        let titles = Set(controller.modeToolbar.subviews.compactMap { ($0 as? NSButton)?.title })
        XCTAssertTrue(titles.isSuperset(of: ["Global", "Local", "Tree", "Flow", "Paths"]), "\(titles)")
        XCTAssertTrue(descendants(of: controller.splitView.subviews[1]).allSatisfy { $0 !== controller.modeToolbar })
    }

    func testTheSwitcherNarrowsWithTheWindow() throws {
        let (controller, window) = try makeStudio()
        let wide = controller.modeSwitcher.frame.width
        window.setContentSize(NSSize(width: 900, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        controller.updateModeSwitcherWidth()
        controller.modeSwitcher.layoutSubtreeIfNeeded()
        XCTAssertLessThan(controller.modeToolbar.bounds.width, wide)
        for button in controller.modeToolbar.subviews {
            XCTAssertLessThanOrEqual(button.frame.maxX, controller.modeToolbar.bounds.maxX + 0.5)
        }
    }

    func testTheToolsFloatOverTheBottomOfTheGraphAndFollowTheView() throws {
        let (controller, window) = try makeStudio()
        let panel = controller.splitView.subviews[1]
        let frame = controller.bottomBar.convert(controller.bottomBar.bounds, to: panel)
        XCTAssertEqual(frame.midX, panel.bounds.midX, accuracy: 1)
        XCTAssertEqual(panel.isFlipped ? panel.bounds.maxY - frame.maxY : frame.minY, 14, accuracy: 1)

        var tips = toolTips(in: controller.bottomBar)
        XCTAssertTrue(tips.isSuperset(of: ["Select and move nodes", "Add node", "Zoom in", "Command palette (⌘K)"]), "\(tips)")
        XCTAssertTrue(toolTips(in: controller.titlebarControls).contains("Simulator: run the planned interactions"))

        controller.setViewMode(.flow)
        tips = toolTips(in: controller.bottomBar)
        XCTAssertTrue(tips.isSuperset(of: ["Add a planned screen", "Variables: their initial values",
                                           "Reset layout"]), "\(tips)")
        XCTAssertFalse(tips.contains("Add node"))
        let before = controller.userFlow.flow.screens.count
        let add = try XCTUnwrap(descendants(of: controller.bottomBar).first { $0.toolTip == "Add a planned screen" } as? NSButton)
        add.performClick(nil)
        XCTAssertEqual(controller.userFlow.flow.screens.count, before + 1)

        controller.setViewMode(.tree)
        tips = toolTips(in: controller.bottomBar)
        XCTAssertTrue(tips.isSuperset(of: ["Expand all", "Collapse all"]), "\(tips)")
        XCTAssertFalse(tips.contains("Reset layout"))
        withExtendedLifetime(window) {}
    }

    func testTheToolsFitANarrowGraph() throws {
        let (controller, window) = try makeStudio(width: 900)
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        for mode in StudioViewMode.offered {
            controller.setViewMode(mode)
            window.contentView?.layoutSubtreeIfNeeded()
            let panel = controller.splitView.subviews[1]
            let frame = controller.bottomBar.convert(controller.bottomBar.bounds, to: panel)
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, mode.title)
            XCTAssertLessThanOrEqual(frame.maxX, panel.bounds.maxX + 0.5, mode.title)
        }
    }

    func testTheTimelineClearsTheTools() throws {
        let (controller, window) = try makeStudio()
        controller.setViewMode(.history)
        window.contentView?.layoutSubtreeIfNeeded()
        let timeline = controller.forceGraph.timelineBar
        XCTAssertFalse(timeline.isHidden)
        XCTAssertFalse(timeline.convert(timeline.bounds, to: nil).intersects(controller.bottomBar.convert(controller.bottomBar.bounds, to: nil)))
    }

    func testTheSidePanelsAreSeparateCards() throws {
        let (controller, window) = try makeStudio()
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        window.contentView?.layoutSubtreeIfNeeded()
        func cards(_ index: Int) -> [NSView] {
            descendants(of: controller.splitView.subviews[index]).filter { $0.identifier?.rawValue == "floatingCard" && !$0.isHiddenOrHasHiddenAncestor }
        }
        XCTAssertEqual(cards(0).count, 3, "Explorer, Modules and Nodes")
        XCTAssertEqual(cards(2).count, 2, "Node details and Canvas")
        for index in [0, 2] {
            let panel = controller.splitView.subviews[index]
            for card in cards(index) {
                XCTAssertGreaterThan(card.layer?.cornerRadius ?? 0, 6)
                XCTAssertNotEqual(panel.layer?.backgroundColor, card.layer?.backgroundColor, "The card stands out of the window")
                let frame = card.convert(card.bounds, to: panel)
                XCTAssertTrue(panel.bounds.insetBy(dx: 1.5, dy: 1.5).contains(frame), "\(frame) in \(panel.bounds)")
            }
        }
        let column = cards(0).map { $0.convert($0.bounds, to: nil) }.sorted { $0.minY < $1.minY }
        for (lower, upper) in zip(column, column.dropFirst()) {
            XCTAssertEqual(upper.minY - lower.maxY, 4, accuracy: 1, "A gap between cards")
        }
        // The Flow view's library is a card too.
        controller.setViewMode(.flow)
        XCTAssertEqual(cards(0).count, 1)
    }
}
