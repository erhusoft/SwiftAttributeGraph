import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class FlowPrefabTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "FlowPrefabTests-\(UUID().uuidString)")! }

    private func studio(_ defaults: UserDefaults, project: String = "App") throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = defaults
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1700, height: 950),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        controller.setNavigationVisible(true, animated: false, persist: false)
        let source = """
        import SwiftUI
        struct HomeScreen: View { var body: some View { Text("Home").onAppear {} } }
        struct DetailScreen: View { var body: some View { Button("Close") {} } }
        """
        try controller.loadProjectMap(ProjectMapGenerator.generate(sources: ["Sources/App.swift": source], project: project))
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func seed(_ flow: UserFlowView) throws -> (screen: String, event: String) {
        let home = try XCTUnwrap(flow.flow.screens.first { $0.name == "HomeScreen" })
        let detail = try XCTUnwrap(flow.flow.screens.first { $0.name == "DetailScreen" })
        let event = try XCTUnwrap(flow.addEvent(to: home.id, kind: "Button"))
        flow.rename(event, to: "Continue")
        let condition = try XCTUnwrap(flow.addStep(.condition(expression: "isReady"), into: .init(event: event)))
        _ = flow.addStep(.action(.openSheet(target: detail.id, detent: .both, grabber: false, swipeToDismiss: false)),
                         into: .init(event: event, parent: condition))
        let delay = try XCTUnwrap(flow.addStep(.delay(seconds: 2), into: .init(event: event, parent: condition, branch: .otherwise)))
        _ = flow.addStep(.action(.goToURL(url: "https://example.com")), into: .init(event: event, parent: delay))
        return (home.id, event)
    }

    func testSavingScreenAndTriggerKeepsOnlyPlannedChainsAndNamesTargets() throws {
        let (controller, _) = try studio(defaults())
        let flow = controller.userFlow
        let source = try seed(flow)
        let screen = try XCTUnwrap(flow.savePrefab(from: source.screen, named: "Home kit"))
        let trigger = try XCTUnwrap(flow.savePrefab(from: source.event, named: "Continue kit"))
        XCTAssertEqual(screen.screenName, "HomeScreen")
        XCTAssertEqual(screen.events.map(\.title), ["Continue"], "Real events are not part of a screen prefab")
        XCTAssertNil(trigger.screenName)
        XCTAssertEqual(trigger.events.map(\.kind), ["Button"])
        XCTAssertEqual(screen.events.first?.nodes.count, 4)
        XCTAssertEqual(trigger.events.first?.nodes.compactMap { $0.content.actionTarget }, ["DetailScreen"])
        XCTAssertEqual(flow.prefabs.map(\.name), ["Home kit", "Continue kit"])
        XCTAssertNil(flow.savePrefab(from: source.event, named: "  "))
        XCTAssertNil(flow.savePrefab(from: "missing", named: "Missing"))
        XCTAssertEqual(flow.prefabs.count, 2)
    }

    func testClickAndDropInsertIndependentChainsAndResolveExistingTargets() throws {
        let (controller, _) = try studio(defaults())
        let flow = controller.userFlow
        let source = try seed(flow)
        let screen = try XCTUnwrap(flow.savePrefab(from: source.screen, named: "Home kit"))
        let trigger = try XCTUnwrap(flow.savePrefab(from: source.event, named: "Continue kit"))
        let originalIDs = Set(flow.design.nodes.map(\.id))
        try XCTUnwrap(controller.flowLibrary.chip(for: screen.libraryItem.id)).performClick(nil)
        let copied = try XCTUnwrap(flow.flow.screen(try XCTUnwrap(flow.documentView.selectedID)))
        XCTAssertEqual(copied.name, "HomeScreen 2")
        XCTAssertEqual(copied.events.map(\.title), ["Continue"])
        XCTAssertEqual(copied.events.first?.steps.count, 5, "Includes the Else row")
        XCTAssertTrue(originalIDs.isDisjoint(with: flow.design.nodes.filter { $0.event == copied.events.first?.id }.map(\.id)))
        let target = try XCTUnwrap(flow.flow.screens.first { $0.name == "DetailScreen" })
        XCTAssertEqual(copied.events.first?.steps.compactMap { $0.action?.target }, [target.id])

        let point = NSPoint(x: flow.documentView.contentFrame.maxX + 300, y: flow.documentView.contentFrame.minY + 40)
        XCTAssertTrue(flow.drop(screen.libraryItem, at: point))
        let dropped = try XCTUnwrap(flow.documentView.selectedID)
        XCTAssertEqual(flow.documentView.cardFrame(of: dropped)?.origin, point)
        let row = try XCTUnwrap(flow.documentView.eventFrame(of: copied.events[0].id))
        XCTAssertTrue(flow.drop(trigger.libraryItem, at: NSPoint(x: row.midX, y: row.midY)))
        XCTAssertEqual(flow.flow.screen(copied.id)?.events.count, 2, "A trigger prefab adds a trigger even on a planned row")
        let added = try XCTUnwrap(flow.flow.event(try XCTUnwrap(flow.documentView.selectedID)))
        XCTAssertEqual(added.title, "Continue")
        XCTAssertEqual(added.steps.compactMap { $0.action?.target }, [target.id])
        XCTAssertTrue(Set(added.steps.map(\.id)).isDisjoint(with: copied.events[0].steps.map(\.id)))
        controller.showFlowDetails(copied.id)
        try XCTUnwrap(controller.flowLibrary.chip(for: trigger.libraryItem.id)).performClick(nil)
        XCTAssertEqual(flow.flow.screen(copied.id)?.events.count, 3)
        XCTAssertFalse(flow.drop(trigger.libraryItem, at: NSPoint(x: point.x + 800, y: point.y + 800)))
    }

    func testMissingTargetsStayNilAndPlannedTargetsResolveByName() throws {
        let prefs = defaults()
        let (controller, _) = try studio(prefs)
        let flow = controller.userFlow
        let source = try seed(flow)
        let prefab = try XCTUnwrap(flow.savePrefab(from: source.event, named: "Navigate"))
        let (other, _) = try studio(prefs, project: "Other")
        var design = FlowDesign()
        let host = design.addScreen(named: "Host")
        other.userFlow.setMap(ProjectMap(version: 1, project: "Empty", nodes: [], edges: []))
        other.userFlow.replaceDesign(design)
        let missing = try XCTUnwrap(other.userFlow.insertPrefab(prefab, on: host))
        XCTAssertTrue(other.userFlow.flow.event(missing)!.steps.compactMap(\.action).allSatisfy { $0.target == nil })
        design = other.userFlow.design
        let planned = design.addScreen(named: "DetailScreen")
        other.userFlow.replaceDesign(design)
        let resolved = try XCTUnwrap(other.userFlow.insertPrefab(prefab, on: host))
        XCTAssertEqual(other.userFlow.flow.event(resolved)?.steps.compactMap { $0.action?.target }, [planned])
    }

    func testLibraryQuickAddSearchRenameDeleteAndPersistenceAcrossProjects() throws {
        let prefs = defaults()
        let (controller, _) = try studio(prefs)
        let flow = controller.userFlow
        let source = try seed(flow)
        let screen = try XCTUnwrap(flow.savePrefab(from: source.screen, named: "Home kit"))
        let trigger = try XCTUnwrap(flow.savePrefab(from: source.event, named: "Continue kit"))
        let library = controller.flowLibrary
        for tab in [FlowLibraryTab.screens, .triggers] {
            library.setTab(tab)
            XCTAssertEqual(library.visibleGroupTitles.first, "My prefabs")
            XCTAssertEqual(library.sections.first?.items.first?.symbol, "shippingbox")
        }
        library.setTab(.all)
        library.setQuery("kit")
        XCTAssertEqual(library.visibleItemTitles, ["Home kit", "Continue kit"])
        library.setQuery("")
        XCTAssertTrue(library.instructionText.contains("press A"))
        XCTAssertEqual(flow.quickAddItems(for: nil, query: "Home kit").map(\.id), [screen.libraryItem.id])
        XCTAssertEqual(flow.quickAddItems(for: source.screen, query: "Continue kit").map(\.id), [trigger.libraryItem.id])
        flow.select(nil)
        XCTAssertNotNil(flow.quickAdd(screen.libraryItem))
        let copied = try XCTUnwrap(flow.documentView.selectedID)
        XCTAssertNotNil(flow.quickAdd(trigger.libraryItem))
        XCTAssertEqual(flow.targetScreen, copied)

        XCTAssertEqual(library.prefabMenu(for: screen.id)?.items.map(\.title), ["Rename…", "Delete"])
        flow.requestPrefabName = { _, _ in "Renamed kit" }
        let menu = try XCTUnwrap(library.prefabMenu(for: screen.id))
        menu.performActionForItem(at: 0)
        XCTAssertEqual(flow.prefabs.map(\.name), ["Renamed kit", "Continue kit"])
        flow.confirmPrefabDeletion = { _ in false }
        library.prefabMenu(for: trigger.id)?.performActionForItem(at: 1)
        XCTAssertEqual(flow.prefabs.count, 2)
        flow.confirmPrefabDeletion = { _ in true }
        library.prefabMenu(for: trigger.id)?.performActionForItem(at: 1)
        XCTAssertEqual(flow.prefabs.map(\.name), ["Renamed kit"])
        XCTAssertFalse(flow.renamePrefab(screen.id, to: "  "))
        let (reopened, _) = try studio(prefs, project: "DifferentProject")
        XCTAssertEqual(reopened.userFlow.prefabs, flow.prefabs)
        XCTAssertNotNil(reopened.flowLibrary.chip(for: screen.libraryItem.id))
        XCTAssertNotNil(prefs.data(forKey: "UserFlow.prefabs"))
    }

    func testDetailsAndContextMenusSaveRealAndPlannedScreensAndEvents() throws {
        let (controller, _) = try studio(defaults())
        let flow = controller.userFlow
        let source = try seed(flow)
        let planned = try XCTUnwrap(flow.addScreen(from: .init(name: "Welcome", events: [.button("Go")])) )
        let event = try XCTUnwrap(flow.flow.screen(source.screen)?.events.first { !$0.isPlanned })
        for id in [source.screen, source.event, planned, event.id] {
            controller.showFlowDetails(id)
            flow.requestPrefabName = { title, initial in
                XCTAssertEqual(title, "Save as prefab")
                XCTAssertFalse(initial.isEmpty)
                return "Saved \(id)"
            }
            try XCTUnwrap(controller.inspectorButton(identifier: "flow.savePrefab")).performClick(nil)
            XCTAssertTrue(flow.contextMenu(for: id)?.items.contains { $0.title == "Save as prefab…" } == true)
        }
        flow.requestPrefabName = { _, _ in "From row" }
        let row = try XCTUnwrap(flow.documentView.eventFrame(of: source.event))
        let menu = try XCTUnwrap(flow.documentView.contextMenu(at: NSPoint(x: row.midX, y: row.midY)))
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Save as prefab…" }))
        XCTAssertEqual(flow.prefabs.last?.name, "From row")
        XCTAssertEqual(flow.prefabs.count, 5)
    }

    func testCopyingTwoThousandLevelsIntoAndOutOfPrefabIsIterative() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Deep")
        let event = design.addEvent(to: screen, title: "Deep trigger", kind: "onAppear")
        var parent: String?
        for index in 0..<2000 {
            parent = design.add(index.isMultiple(of: 2) ? .condition(expression: "ok") : .delay(seconds: 1),
                                into: .init(event: event, parent: parent))
        }
        let flow = UserFlow().applying(design)
        let prefab = try XCTUnwrap(FlowPrefab.capture(screen, named: "Deep kit", flow: flow, design: design))
        let decoded = try JSONDecoder().decode(FlowPrefab.self, from: JSONEncoder().encode(prefab))
        var copy = FlowDesign()
        let inserted = try XCTUnwrap(copy.insertPrefab(decoded, screens: flow.screens))
        let copied = UserFlow().applying(copy)
        XCTAssertEqual(copied.screen(inserted)?.events.first?.steps.last?.depth, 0, "The final Else row belongs to the outer condition")
        XCTAssertEqual(copied.screen(inserted)?.events.first?.steps.map(\.depth).max(), 1999)
        XCTAssertEqual(copy.nodes.count, 2000)
        XCTAssertTrue(Set(copy.nodes.map(\.id)).isDisjoint(with: design.nodes.map(\.id)))
        XCTAssertTrue(copy.nodes.dropFirst().allSatisfy { $0.parent != nil })
    }

    func testSavingFromTwoOpenControllersKeepsTheAppWideCatalog() throws {
        let prefs = defaults()
        let (first, _) = try studio(prefs)
        let (second, _) = try studio(prefs, project: "Second")
        let firstScreen = try XCTUnwrap(first.userFlow.flow.screens.first?.id)
        let secondScreen = try XCTUnwrap(second.userFlow.flow.screens.first?.id)
        let one = try XCTUnwrap(first.userFlow.savePrefab(from: firstScreen, named: "First"))
        let two = try XCTUnwrap(second.userFlow.savePrefab(from: secondScreen, named: "Second"))
        XCTAssertEqual(second.userFlow.prefabs.map(\.name), ["First", "Second"])
        XCTAssertTrue(first.userFlow.renamePrefab(one.id, to: "Renamed"))
        let (reopened, _) = try studio(prefs)
        XCTAssertEqual(reopened.userFlow.prefabs.map(\.id), [one.id, two.id])
        XCTAssertEqual(reopened.userFlow.prefabs.map(\.name), ["Renamed", "Second"])
    }
}

private extension FlowDesign.Node.Content {
    var actionTarget: String? { if case .action(let action) = self { action.target } else { nil } }
}
