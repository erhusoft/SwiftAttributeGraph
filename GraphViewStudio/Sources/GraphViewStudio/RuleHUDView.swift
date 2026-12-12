import AppKit

/// What the rule HUD shows at one moment.
struct RuleHUDSnapshot {
    var rules: [String: Int]
    var tickDuration: TimeInterval
    var drawDuration: TimeInterval
    var framesPerSecond: Double
    var visibleNodes: Int
    var engines: [(name: String, attributes: UInt64, updates: UInt64)]
}

/// A small translucent overlay (⌥⌘D) with how many times each rule re-evaluated, how many per second right now, and
/// what a frame costs: simulation tick and drawing.
@MainActor
final class RuleHUDView: NSVisualEffectView {
    var provider: (() -> RuleHUDSnapshot)?
    var onReset: (() -> Void)?
    private let body = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var previous: (time: CFTimeInterval, rules: [String: Int])?
    private(set) var renderedText = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        StudioTheme.fill(self, with: StudioTheme.panel)
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = StudioTheme.border.themed
        setAccessibilityLabel("Rule counters")
        let title = StudioTheme.sectionLabel("RULE RE-EVALUATIONS")
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetTapped))
        reset.isBordered = false
        reset.font = StudioTheme.font(10.5, .medium)
        reset.contentTintColor = StudioTheme.accent
        body.font = StudioTheme.mono(10.5)
        body.textColor = StudioTheme.textSecondary
        body.maximumNumberOfLines = 0
        for view in [title, reset, body] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            reset.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            reset.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            widthAnchor.constraint(equalToConstant: 300),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHidden: Bool {
        didSet { isHidden ? stop() : start() }
    }

    private func start() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        previous = nil
    }

    /// Reads a fresh snapshot and redraws the text.
    func refresh() {
        guard let snapshot = provider?() else { return }
        let now = CACurrentMediaTime()
        let elapsed = previous.map { now - $0.time } ?? 0
        var lines: [String] = []
        let width = max(18, snapshot.rules.keys.map(\.count).max() ?? 0)
        lines.append("rule".padding(toLength: width, withPad: " ", startingAt: 0) + "   total    /s")
        for (rule, total) in snapshot.rules.sorted(by: { $0.key < $1.key }) {
            let delta = total - (previous?.rules[rule] ?? total)
            let rate = elapsed > 0 ? Double(max(0, delta)) / elapsed : 0
            lines.append(rule.padding(toLength: width, withPad: " ", startingAt: 0)
                         + String(format: " %7d %5.0f", total, rate))
        }
        if snapshot.rules.isEmpty { lines.append("no evaluations since reset") }
        lines.append("")
        lines.append(String(format: "frame  tick %.2f ms · draw %.2f ms", snapshot.tickDuration * 1000, snapshot.drawDuration * 1000))
        lines.append(String(format: "       %d nodes · %.0f fps", snapshot.visibleNodes, snapshot.framesPerSecond))
        for engine in snapshot.engines {
            lines.append("\(engine.name)  \(engine.attributes) attrs · \(engine.updates) updates")
        }
        renderedText = lines.joined(separator: "\n")
        body.stringValue = renderedText
        previous = (now, snapshot.rules)
    }

    @objc private func resetTapped() {
        onReset?()
        previous = nil
        refresh()
    }
}
