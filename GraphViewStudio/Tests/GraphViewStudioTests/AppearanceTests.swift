import AppKit
import XCTest
@testable import GraphViewStudio

/// The light and dark looks: colors that follow the choice, also in the layers that keep a plain color.
@MainActor
final class AppearanceTests: XCTestCase {
    private var saved = StudioAppearance.automatic

    override func setUp() async throws { saved = StudioTheme.preference }
    override func tearDown() async throws { StudioTheme.choose(saved, persist: false) }

    private func brightness(_ color: CGColor?) throws -> CGFloat {
        try XCTUnwrap(XCTUnwrap(color).converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components)[0]
    }

    func testEverySurfaceFollowsTheChoice() throws {
        for (choice, isLight) in [(StudioAppearance.light, true), (.dark, false), (.light, true)] {
            StudioTheme.choose(choice, persist: false)
            for color in [StudioTheme.window, StudioTheme.canvas, StudioTheme.sidebar, StudioTheme.panel, StudioTheme.control, StudioTheme.node] {
                XCTAssertEqual(try brightness(color.themed) > 0.5, isLight)
            }
            XCTAssertEqual(try brightness(StudioTheme.textPrimary.themed) < 0.5, isLight)
        }
    }

    func testTheOpenWindowIsRepaintedWithoutRebuildingIt() throws {
        StudioTheme.choose(.dark, persist: false)
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "AppearanceTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.contentView?.layoutSubtreeIfNeeded()
        let panel = controller.splitView.subviews[0]
        XCTAssertLessThan(try brightness(panel.layer?.backgroundColor), 0.5)
        StudioTheme.choose(.light, persist: false)
        XCTAssertGreaterThan(try brightness(panel.layer?.backgroundColor), 0.5)
        XCTAssertEqual(controller.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .aqua)
        // No layer keeps a dark surface behind.
        var pending: [NSView] = [controller.splitView]
        while let view = pending.popLast() {
            if let color = view.layer?.backgroundColor, color.alpha > 0.9, view.bounds.width > 20 || view.bounds.isEmpty == false && view.bounds.height > 20,
               let gray = NSColor(cgColor: color)?.usingColorSpace(.sRGB), gray.saturationComponent < 0.1 {
                XCTAssertGreaterThan(try brightness(color), 0.5, "\(type(of: view)) \(view.identifier?.rawValue ?? "")")
            }
            pending.append(contentsOf: view.subviews.filter { !($0 is AppearancePicker) })
        }
        StudioTheme.choose(.dark, persist: false)
        XCTAssertLessThan(try brightness(panel.layer?.backgroundColor), 0.5)
    }

    func testThePickerChoosesTheLook() throws {
        StudioTheme.choose(.dark, persist: false)
        let picker = AppearancePicker()
        let buttons = picker.arrangedSubviews.compactMap { $0 as? StudioTitlebarButton }
        XCTAssertEqual(buttons.filter(\.isSelected).map(\.toolTip), ["Dark appearance"])
        StudioTheme.choose(.light, persist: false)
        XCTAssertEqual(buttons.filter(\.isSelected).map(\.toolTip), ["Light appearance"])
    }

    func testTheEmptyDetailsOfferTheLook() throws {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "AppearanceTests-\(UUID().uuidString)")!
        controller.loadViewIfNeeded()
        controller.setDetailsVisible(true, animated: false, persist: false)
        var pending: [NSView] = [controller.splitView.subviews[2]]
        var found = false
        while let view = pending.popLast() {
            if view is AppearancePicker { found = true }
            pending.append(contentsOf: view.subviews)
        }
        XCTAssertTrue(found)
    }

    func testSectionTitlesReadAsSentences() {
        XCTAssertEqual(StudioTheme.sectionLabel("NODE DETAILS").stringValue, "Node details")
        XCTAssertEqual(StudioTheme.sectionLabel("PATH · 3 hops").stringValue, "Path · 3 hops")
        XCTAssertEqual(StudioTheme.sectionLabel("Node Types").stringValue, "Node Types")
    }
}
