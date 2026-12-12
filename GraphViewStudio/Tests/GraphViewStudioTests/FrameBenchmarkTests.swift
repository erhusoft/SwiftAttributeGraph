import AppKit
import XCTest
@testable import GraphViewStudio

/// Per-frame cost of the force graph with large synthetic graphs. Skipped unless `GVS_BENCHMARK=1`; run it in release:
///
///     GVS_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter FrameBenchmarkTests
@MainActor
final class FrameBenchmarkTests: XCTestCase {
    /// A deterministic graph: modules of uneven size, a spanning tree plus extra links, half of the nodes functions.
    static func syntheticGraph(count: Int, seed: UInt64 = 42) -> ([CallMapNode], [CallMapEdge]) {
        var state = seed
        func random(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        let modules = (0..<14).map { "Module\($0)" }
        var nodes: [CallMapNode] = []
        nodes.reserveCapacity(count)
        for index in 0..<count {
            let module = modules[min(modules.count - 1, Int(Double(random(1000)) / 1000 * Double(random(modules.count) + 1)))]
            nodes.append(CallMapNode(id: "n\(index)", title: "symbol\(index)", subtitle: index % 2 == 0 ? "Function" : "File",
                                     layer: .publicAPI, moduleName: module, filePath: "Sources/\(module)/File\(index / 8).swift",
                                     perfBadge: "", summary: "", position: .zero, defaultPosition: .zero))
        }
        var edges: [CallMapEdge] = []
        for index in 1..<count {
            edges.append(CallMapEdge(from: "n\(random(index))", to: "n\(index)", label: ""))
            if random(2) == 0 { edges.append(CallMapEdge(from: "n\(index)", to: "n\(random(count))", label: "")) }
        }
        return (nodes, edges)
    }

    private struct Timing: CustomStringConvertible {
        let samples: [Double]
        var median: Double { samples.sorted()[samples.count / 2] }
        var p95: Double { samples.sorted()[min(samples.count - 1, Int(Double(samples.count) * 0.95))] }
        var description: String { String(format: "median %6.2f ms  p95 %6.2f ms", median * 1000, p95 * 1000) }
    }

    private func measure(count: Int, labels: Bool, frames: Int = 40) -> (tick: Timing, draw: Timing, snapshot: Timing, links: Int, rendered: Int) {
        let view = ForceGraphView(frame: NSRect(x: 0, y: 0, width: 1400, height: 800))
        view.animates = false
        let (nodes, edges) = Self.syntheticGraph(count: count)
        view.setGraph(nodes: nodes, edges: edges)
        view.setFilter(\.showLabels, to: labels)
        view.fitAll()
        view.simulation.reheat(1)
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        var ticks: [Double] = []
        var draws: [Double] = []
        var snapshots: [Double] = []
        var renderedAfterFirstFrame = 0
        for frame in 0..<frames {
            if frame == 1 { renderedAfterFirstFrame = view.sprites.renderedCount }
            var start = CACurrentMediaTime()
            view.simulation.tick(topology: view.topology, settings: view.model.settings)
            ticks.append(CACurrentMediaTime() - start)
            start = CACurrentMediaTime()
            view.cacheDisplay(in: view.bounds, to: rep)
            snapshots.append(CACurrentMediaTime() - start)
            draws.append(view.lastDrawDuration)
        }
        return (Timing(samples: ticks), Timing(samples: draws), Timing(samples: snapshots), view.topology.links.count,
                view.sprites.renderedCount - renderedAfterFirstFrame)
    }

    /// The first frame of a large generated map, when its nodes still sit close together and its links overlap.
    /// Stroked as one path per color, Core Graphics resolved every overlap at once and a 10,000-node map never
    /// showed its window; in small batches the frame stays fast.
    func testFirstFrameOfOverlappingLinksDrawsQuickly() throws {
        var sources: [String: String] = [:]
        for file in 0..<835 {
            var text = "struct T\(file) {\n"
            for function in 0..<9 {
                let target = function == 0 ? (file * 31 + 7) % 835 : (file + 10 * (function + 1)) % 835
                text += "    func f\(file)_\(function)() { f\(target)_\(function)(); helper\(file)() }\n"
            }
            sources["Sources/M\(file % 10)/F\(file).swift"] = text + "}\nfunc helper\(file)() {}\n"
        }
        let map = try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: "Overlap"))
        // Loaded as the app does, with the map's link colors and dashes.
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FrameBenchmarkTests.overlap")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        try controller.loadProjectMap(map)
        window.contentView?.layoutSubtreeIfNeeded()
        let center = controller.splitView.subviews[1]
        let rep = try XCTUnwrap(center.bitmapImageRepForCachingDisplay(in: center.bounds))
        let start = CACurrentMediaTime()
        center.cacheDisplay(in: center.bounds, to: rep)
        let elapsed = CACurrentMediaTime() - start
        print(String(format: "overlapping links: %d nodes, %d links, first frame %.0f ms",
                     map.nodes.count, map.edges.count, elapsed * 1000))
        XCTAssertLessThan(elapsed, 3, "The first frame of a large map must not stall")
    }

    func testFrameCostWithLargeGraphs() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_BENCHMARK"] == "1", "Set GVS_BENCHMARK=1 to run")
        for count in [2_000, 10_000] {
            for labels in [true, false] {
                let result = measure(count: count, labels: labels)
                print(String(format: "BENCH %6d nodes %6d links labels:%@  tick %@ | draw() %@ | snapshot %@ | sprites rendered after frame 1: %d",
                             count, result.links, labels ? "on " : "off", result.tick.description, result.draw.description,
                             result.snapshot.description, result.rendered))
            }
        }
    }

    /// The repulsion split between cores gives exactly the positions one thread gives.
    func testParallelRepulsionMatchesOneThread() {
        let (nodes, edges) = Self.syntheticGraph(count: 4_000, seed: 7)
        func run(parallel: Bool) -> [CGPoint] {
            let view = ForceGraphView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            view.animates = false
            view.simulation.parallelRepulsion = parallel
            view.setGraph(nodes: nodes, edges: edges)
            view.simulation.reheat(1)
            for _ in 0..<12 { view.simulation.tick(topology: view.topology, settings: view.model.settings) }
            return view.simulation.positions
        }
        let one = run(parallel: false), many = run(parallel: true)
        XCTAssertEqual(one.count, 4_000)
        XCTAssertEqual(one, many)
    }

    /// Opening a 12 000-node map and using it, as the app does (animated simulation). Run like the frame benchmark.
    func testMapLoadAndInteractionCost() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_BENCHMARK"] == "1", "Set GVS_BENCHMARK=1 to run")
        var sources: [String: String] = [:]
        for file in 0..<1_000 {
            var text = "struct T\(file) {\n"
            for function in 0..<9 {
                text += "    func f\(file)_\(function)() { f\((file * 7 + function) % 1000)_\(function)(); helper\(file)() }\n"
            }
            sources["Sources/Big/F\(file).swift"] = text + "}\nfunc helper\(file)() {}\n"
        }
        func time<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let start = CACurrentMediaTime()
            let result = try body()
            print(String(format: "BENCH %@ %.1f ms", name, (CACurrentMediaTime() - start) * 1000))
            return result
        }
        let map = try time("analyze 1000 files") { try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: "Big")) }
        print("BENCH map \(map.nodes.count) nodes, \(map.edges.count) links")
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FrameBenchmarkTests")!
        controller.loadViewIfNeeded()
        try time("load map") { try controller.loadProjectMap(map) }
        time("select node") { controller.canvas.selectNode(map.nodes.first { $0.name == "f5_3" }!.id) }
        time("search") { controller.search("f12_") }
        time("hide functions") { controller.setNodeType("function", hidden: true) }
        time("show functions") { controller.setNodeType("function", hidden: false) }
        // `GVS_STRESS_REPEAT=n` repeats the interactions n more times, to profile them.
        let repeats = Int(ProcessInfo.processInfo.environment["GVS_STRESS_REPEAT"] ?? "0") ?? 0
        let others = map.nodes.filter { $0.name.hasPrefix("f") }.prefix(max(1, repeats)).map(\.id)
        for round in 0..<repeats {
            time("repeat select node") { controller.revealNode(others[round % others.count]) }
            time("repeat search") { controller.search(round.isMultiple(of: 2) ? "f12_" : "f3_") }
            time("repeat hide functions") { controller.setNodeType("function", hidden: true) }
            time("repeat show functions") { controller.setNodeType("function", hidden: false) }
        }
    }

    /// Writes a synthetic map of about 10,000 nodes in ten modules, to open in the app:
    /// `GVS_WRITE_MAP=/path/map.json swift test --filter testWriteTenThousandNodeMap`.
    func testWriteTenThousandNodeMap() throws {
        guard let path = ProcessInfo.processInfo.environment["GVS_WRITE_MAP"] else { throw XCTSkip("Set GVS_WRITE_MAP to a .json path") }
        let modules = ["Core", "Graph", "Layout", "Render", "Storage", "Network", "Input", "Animation", "Text", "Debug"]
        var sources: [String: String] = [:]
        for file in 0..<835 {
            let module = modules[file % modules.count]
            var text = "struct T\(file) {\n"
            for function in 0..<9 {
                // Mostly calls inside the module, some across modules.
                let target = function == 0 ? (file * 31 + 7) % 835 : (file + modules.count * (function + 1)) % 835
                text += "    func f\(file)_\(function)() { f\(target)_\(function)(); helper\(file)() }\n"
            }
            sources["Sources/\(module)/F\(file).swift"] = text + "}\nfunc helper\(file)() {}\n"
        }
        let document = try SwiftCodeGraphSource.document(sources: sources, project: "Stress10k")
        let map = try ProjectMap(document: document)
        XCTAssertGreaterThanOrEqual(map.nodes.count, 10_000)
        try JSONEncoder().encode(map).write(to: URL(fileURLWithPath: path))
        print("WROTE \(path): \(map.nodes.count) nodes, \(map.edges.count) links")
    }

    /// Opens a map file the way the app does and times loading, selecting and a frame of every view:
    /// `GVS_STRESS_MAP=/path/map.json swift test -c release -Xswiftc -enable-testing --filter testStressMapInEveryView`.
    func testStressMapInEveryView() throws {
        guard let path = ProcessInfo.processInfo.environment["GVS_STRESS_MAP"] else { throw XCTSkip("Set GVS_STRESS_MAP to a map .json") }
        // Standard error is unbuffered: a run that stalls still shows how far it got.
        func report(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }
        func time<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let start = CACurrentMediaTime()
            let result = try body()
            report(String(format: "STRESS %@ %.1f ms", name, (CACurrentMediaTime() - start) * 1000))
            return result
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let map = try time("decode") { try JSONDecoder().decode(ProjectMap.self, from: data) }
        report("STRESS map \(map.nodes.count) nodes, \(map.edges.count) links")
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FrameBenchmarkTests.stress")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.memoryGraph.animates = false
        try time("load map") { try controller.loadProjectMap(map) }
        window.contentView?.layoutSubtreeIfNeeded()
        let center = controller.splitView.subviews[1]
        // `GVS_STRESS_CENTER=1500x900` grows the window until the center view has that size (a full screen);
        // `GVS_STRESS_SCALE=2` renders every frame at that many device pixels per point (Retina), as on screen.
        if let size = ProcessInfo.processInfo.environment["GVS_STRESS_CENTER"]?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2 {
            for _ in 0..<4 {
                let content = window.contentView?.frame.size ?? .zero
                window.setContentSize(NSSize(width: content.width + size[0] - center.bounds.width,
                                             height: content.height + size[1] - center.bounds.height))
                window.contentView?.layoutSubtreeIfNeeded()
            }
        }
        let scale = max(1, Int(ProcessInfo.processInfo.environment["GVS_STRESS_SCALE"] ?? "1") ?? 1)
        // `GVS_STRESS_FRAMES` frames per measurement (6 by default): more, to attach a profiler with `sample`.
        let frameCount = max(1, Int(ProcessInfo.processInfo.environment["GVS_STRESS_FRAMES"] ?? "6") ?? 6)
        // `GVS_STRESS_ONLY=Groups` measures only the views whose title contains that text.
        let only = ProcessInfo.processInfo.environment["GVS_STRESS_ONLY"]
        let rep = try XCTUnwrap(Self.cachingRep(for: center, scale: scale))
        report(String(format: "STRESS center %.0f x %.0f pt at %dx (%d x %d px, %@)", center.bounds.width, center.bounds.height,
                      scale, rep.pixelsWide, rep.pixelsHigh, rep.colorSpace.localizedName ?? rep.colorSpaceName.rawValue))
        time("first frame") { center.cacheDisplay(in: center.bounds, to: rep) }
        report(String(format: "STRESS force graph drawn at %.0fx", controller.forceGraph.lastDrawScale))
        let hub = try XCTUnwrap(map.nodes.first { $0.name.hasPrefix("f1_") })
        time("select node") { controller.revealNode(hub.id) }
        for mode in StudioViewMode.allCases where only.map({ mode.title.contains($0) }) ?? true {
            time("switch to \(mode.title)") {
                controller.setViewMode(mode)
                window.contentView?.layoutSubtreeIfNeeded()
            }
            let graph = controller.forceGraph
            /// Caches the center view `frameCount` times after `prepare`; reports the whole snapshot and, in the force graph
            /// views, the time of the graph's own `draw(_:)` (the snapshot adds the panels' shadows, which Core Animation
            /// composites on the GPU on screen).
            func measure(_ name: String, prepare: () -> Void) {
                var frames: [Double] = []
                var draws: [Double] = []
                for _ in 0..<frameCount {
                    prepare()
                    let start = CACurrentMediaTime()
                    center.cacheDisplay(in: center.bounds, to: rep)
                    frames.append(CACurrentMediaTime() - start)
                    draws.append(graph.lastDrawDuration)
                }
                report("STRESS \(name) \(mode.title) \(Timing(samples: frames))"
                       + (mode.graphMode != nil ? "  | draw() \(Timing(samples: draws))" : ""))
            }
            measure("frame") { if mode.usesCanvas { controller.canvas.pan(by: NSPoint(x: 3, y: 0)) } }
            // `GVS_STRESS_PNG_DIR` keeps the last frame of every view, to compare renders before and after a change.
            let folder = ProcessInfo.processInfo.environment["GVS_STRESS_PNG_DIR"]
            func keep(_ suffix: String) throws {
                guard let folder, let png = rep.representation(using: .png, properties: [:]) else { return }
                let name = mode.title.replacingOccurrences(of: " ", with: "-") + suffix
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
            try keep("")
            guard mode != .memory else { continue }
            // The whole graph fitted to the view: with 10,000 nodes nearly everything is on screen.
            if mode.usesCanvas { controller.canvas.fitAll() } else { controller.forceGraph.fitAll() }
            measure("fit") { if mode.usesCanvas { controller.canvas.pan(by: NSPoint(x: 3, y: 0)) } }
            try keep("-fit")
            guard mode.graphMode != nil else { continue }
            // Frames while the layout moves (a simulation tick, and the camera in 3D): nothing drawn before can be reused.
            measure("moving") {
                graph.simulation.reheat(0.05)
                graph.simulation.tick(topology: graph.topology, settings: graph.model.settings)
                if mode == .threeD { graph.camera.yaw += 0.01 }
                graph.needsDisplay = true
            }
        }
        controller.setViewMode(.global)
        var ticks: [Double] = []
        for _ in 0..<20 {
            let start = CACurrentMediaTime()
            controller.forceGraph.simulation.tick(topology: controller.forceGraph.topology, settings: controller.forceGraph.model.settings)
            ticks.append(CACurrentMediaTime() - start)
        }
        report("STRESS physics tick \(Timing(samples: ticks))")
        time("search") { controller.search("f12_") }
        time("hide functions") { controller.setNodeType("function", hidden: true) }
        time("show functions") { controller.setNodeType("function", hidden: false) }
        // `GVS_STRESS_REPEAT=n` repeats the interactions n more times, to profile them.
        let repeats = Int(ProcessInfo.processInfo.environment["GVS_STRESS_REPEAT"] ?? "0") ?? 0
        let others = map.nodes.filter { $0.name.hasPrefix("f") }.prefix(max(1, repeats)).map(\.id)
        for round in 0..<repeats {
            time("repeat select node") { controller.revealNode(others[round % others.count]) }
            time("repeat search") { controller.search(round.isMultiple(of: 2) ? "f12_" : "f3_") }
            time("repeat hide functions") { controller.setNodeType("function", hidden: true) }
            time("repeat show functions") { controller.setNodeType("function", hidden: false) }
        }
    }

    /// A bitmap to cache `view` into at `scale` device pixels per point; at 1× the view's own (its window's scale).
    static func cachingRep(for view: NSView, scale: Int) -> NSBitmapImageRep? {
        guard var base = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        // `GVS_STRESS_SPACE=screen` tags the bitmap with the main screen's color space (Display P3 on most Macs), the
        // space a window's backing store has on screen; by default it keeps the caching bitmap's own (Generic RGB).
        if ProcessInfo.processInfo.environment["GVS_STRESS_SPACE"] == "screen", let screen = NSScreen.main?.colorSpace {
            base = base.retagging(with: screen) ?? base
        }
        guard scale > 1 else { return base }
        // The same format and color space as the view's own, with `scale` times the pixels.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale,
                                   pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: base.bitsPerSample,
                                   samplesPerPixel: base.samplesPerPixel, hasAlpha: base.hasAlpha, isPlanar: false,
                                   colorSpaceName: base.colorSpaceName, bitmapFormat: base.bitmapFormat, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = NSSize(width: Int(view.bounds.width), height: Int(view.bounds.height))
        return rep?.retagging(with: base.colorSpace)
    }

    /// Canvas, Symbols and Cards (one canvas view) on the real SwiftAttributeGraph map: a redraw and a pointer move,
    /// fitted to the window and at 100 %. Run like the frame benchmark.
    func testCanvasFrameCost() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_BENCHMARK"] == "1", "Set GVS_BENCHMARK=1 to run")
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../AttributeGraph/Sources/SwiftAttributeGraph").standardizedFileURL
        let map = try ProjectMapGenerator.generateSwiftDirectory(folder)
        let display = ProjectGraphDisplay(map: map)
        let graph = display.graph(allNodes: true, hiddenTypes: display.defaultHiddenTypes)
        print("BENCH canvas map \(graph.nodes.count) nodes, \(graph.edges.count) edges")
        for style in [CallMapNodeStyle.symbols, .compact, .cards] {
            let canvas = CallMapCanvasView(frame: NSRect(x: 0, y: 0, width: 1400, height: 850), startsEmpty: true)
            canvas.graphStudioStyle = true
            canvas.setNodeStyle(style)
            canvas.setProjectGraph(nodes: graph.nodes, edges: graph.edges, modules: graph.modules, preservePositions: true, refit: false)
            canvas.setCardPorts(CardPortLayout(map: map, edges: graph.edges))
            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            for (name, setup) in [("fit", { canvas.fitAll() }), ("100%", { canvas.fitAll(); canvas.setZoom(1, around: NSPoint(x: 700, y: 425)) })] {
                setup()
                var draws: [Double] = []
                var moves: [Double] = []
                for frame in 0..<12 {
                    canvas.pan(by: NSPoint(x: frame.isMultiple(of: 2) ? 3 : -3, y: 0))
                    let start = CACurrentMediaTime()
                    canvas.cacheDisplay(in: canvas.bounds, to: rep)
                    draws.append(CACurrentMediaTime() - start)
                    let moveStart = CACurrentMediaTime()
                    canvas.pointerMoved(to: NSPoint(x: 300 + Double(frame) * 40, y: 400))
                    moves.append(CACurrentMediaTime() - moveStart)
                }
                print(String(format: "BENCH canvas %@ %@  draw %@ | pointer move %@", style == .cards ? "cards  " : (style == .compact ? "canvas " : "symbols"), name,
                             Timing(samples: draws).description, Timing(samples: moves).description))
            }
        }
    }

    func testNodeSpritesAreReusedAcrossZoomLevels() throws {
        let cache = NodeSpriteCache()
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let color = StudioTheme.groupPalette[0]
        let key = NodeSpriteCache.colorKey(color)
        // A slow zoom: radii drift by less than the 6 % step, so only a few sprites are rendered for 200 frames.
        for frame in 0..<200 {
            let radius = 3 * (1 + CGFloat(frame) * 0.002)
            cache.draw(in: context, at: CGPoint(x: 200, y: 200), radius: radius, color: color, colorKey: key, dimmed: false,
                       function: false, scale: 2)
        }
        XCTAssertLessThanOrEqual(cache.renderedCount, 8)
        XCTAssertEqual(NodeSpriteCache.colorKey(color), NodeSpriteCache.colorKey(color.usingColorSpace(.sRGB)!))
        XCTAssertNotEqual(NodeSpriteCache.colorKey(color), NodeSpriteCache.colorKey(StudioTheme.groupPalette[1]))
        // A glow never reaches further than 10 pt, and small nodes keep a small footprint.
        XCTAssertEqual(NodeSpriteCache.glow(100), 10)
        XCTAssertLessThan(NodeSpriteCache.extent(radius: 2, function: false, dimmed: false), 7)
    }
}
