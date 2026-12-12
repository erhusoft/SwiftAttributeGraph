import XCTest
@testable import GraphViewStudio

/// How triggers are grouped in the sidebar of the Tree view: entry points, system callbacks and code no one calls.
final class TriggerCategoryTests: XCTestCase {
    func testEntryPointsAreTheEntryNames() {
        for name in ["launch", "main", "applicationDidFinishLaunching", "run", "start", "body"] {
            XCTAssertEqual(TriggerCategory.categorize(name: name), .entryPoint, name)
        }
        // `application` and `scene` start the app only for the launch and connection callbacks.
        XCTAssertEqual(TriggerCategory.categorize(name: "application", inputs: [
            "_ application: UIApplication", "didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?",
        ]), .entryPoint)
        XCTAssertEqual(TriggerCategory.categorize(name: "scene", inputs: [
            "_ scene: UIScene", "willConnectTo session: UISceneSession", "options connectionOptions: UIScene.ConnectionOptions",
        ]), .entryPoint)
    }

    func testSystemCallbacksFollowTheirNames() {
        let callbacks: [(String, [String])] = [
            ("didReceive", ["action: String", "taskID: UUID"]),
            ("didReceiveRemoteNotification", []),
            ("performBackgroundRefresh", []),
            ("perform", ["_ request: URLRequest"]),
            ("handle", ["_ action: String"]),
            ("handleDeepLink", ["_ link: String"]),
            ("open", ["_ url: URL"]),
            ("openDeepLink", []),
            ("backgroundRefresh", []),
            ("application", ["_ app: UIApplication", "open url: URL", "options: [UIApplication.OpenURLOptionsKey: Any]"]),
            ("scene", ["_ scene: UIScene", "openURLContexts URLContexts: Set<UIOpenURLContext>"]),
            ("userNotificationCenter", ["_ center: UNUserNotificationCenter"]),
            ("didFinish", []),
            ("willResignActive", []),
            ("did", []),
        ]
        for (name, inputs) in callbacks {
            XCTAssertEqual(TriggerCategory.categorize(name: name, inputs: inputs), .systemCallback, name)
        }
    }

    func testEverythingElseIsUnreferenced() {
        let others: [(String, [String])] = [
            ("onTap", []), ("save", []), ("refresh", []), ("open", []), ("open", ["_ task: Task"]),
            ("didactic", []), ("willow", []), ("performance", []), ("handler", []), ("exportAll", []),
        ]
        for (name, inputs) in others {
            XCTAssertEqual(TriggerCategory.categorize(name: name, inputs: inputs), .unreferenced, name)
        }
    }

    func testCategoriesHaveTitlesInSidebarOrder() {
        XCTAssertEqual(TriggerCategory.allCases.map(\.title), ["Entry points", "System & callbacks", "UI events", "Unreferenced"])
        // A UI event is one whatever its name says.
        XCTAssertEqual(TriggerCategory.categorize(name: "launch", uiEvent: "Button"), .uiEvent)
    }

    private let listings = [
        TriggerListing(id: "a", title: "App.launch", module: "Core", category: .entryPoint, conditions: 1, actions: 3),
        TriggerListing(id: "b", title: "App.didReceive", module: "Core", category: .systemCallback, conditions: 0, actions: 1),
        TriggerListing(id: "c", title: "Sync.performBackgroundRefresh", module: "Sync", category: .systemCallback, conditions: 1, actions: 2),
        TriggerListing(id: "d", title: "App.onTap", module: "Core", category: .unreferenced, conditions: 0, actions: 1),
        TriggerListing(id: "e", title: "Sync.exportAll", module: "Sync", category: .unreferenced, conditions: 0, actions: 1),
    ]

    private func outline(_ sections: [TriggerSection]) -> [String] {
        sections.flatMap { section in
            ["\(section.category.title) (\(section.count))\(section.isCollapsed ? " ▸" : "")"] + section.triggers.map { "  " + $0.title }
        }
    }

    func testOutlineGroupsByCategoryInOrder() {
        XCTAssertEqual(outline(TriggerOutline.sections(listings, query: "", hiddenModules: [], collapsed: [])), [
            "Entry points (1)", "  App.launch",
            "System & callbacks (2)", "  App.didReceive", "  Sync.performBackgroundRefresh",
            "Unreferenced (2)", "  App.onTap", "  Sync.exportAll",
        ])
    }

    func testOutlineFiltersBySearchAndHiddenModulesAndCollapses() {
        XCTAssertEqual(outline(TriggerOutline.sections(listings, query: "sync.", hiddenModules: [], collapsed: [])), [
            "System & callbacks (1)", "  Sync.performBackgroundRefresh",
            "Unreferenced (1)", "  Sync.exportAll",
        ], "The query matches Owner.name; a category without matches is left out")
        XCTAssertEqual(outline(TriggerOutline.sections(listings, query: "  core ", hiddenModules: [], collapsed: [])).count, 6,
                       "The query also matches the module")
        XCTAssertEqual(outline(TriggerOutline.sections(listings, query: "", hiddenModules: ["Sync"], collapsed: [])), [
            "Entry points (1)", "  App.launch",
            "System & callbacks (1)", "  App.didReceive",
            "Unreferenced (1)", "  App.onTap",
        ])
        XCTAssertEqual(outline(TriggerOutline.sections(listings, query: "", hiddenModules: [], collapsed: [.systemCallback])), [
            "Entry points (1)", "  App.launch",
            "System & callbacks (2) ▸",
            "Unreferenced (2)", "  App.onTap", "  Sync.exportAll",
        ], "A collapsed category keeps its header and count")
    }
}
