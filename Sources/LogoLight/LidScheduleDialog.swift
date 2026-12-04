import AppKit
import LogoLightCore

/// The Lid Light Schedule… dialog: a "Use a daily schedule" checkbox and two time ranges, each
/// with its own checkbox and a slider with two handles (logo on, logo off), in 15-minute steps.
@MainActor
enum LidScheduleDialog {
    /// Shows the dialog; returns the schedule to save, or nil if it was cancelled.
    static func run(_ schedule: LidLightSchedule) -> LidLightSchedule? {
        let content = ScheduleView(schedule: schedule)
        let alert = NSAlert()
        alert.messageText = "Lit with Lid Closed"
        alert.informativeText = "Drag the handles to choose when the logo stays lit each day, in up to two time ranges. On power, your Mac stays awake so the schedule can switch it back on."
        alert.accessoryView = content
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        alert.layout()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return content.schedule
    }
}

/// The dialog's accessory view.
@MainActor
private final class ScheduleView: NSView {
    private(set) var schedule: LidLightSchedule
    private let useSchedule = NSButton(checkboxWithTitle: "Use a daily schedule", target: nil, action: nil)
    private var rows: [RangeRow] = []

    init(schedule: LidLightSchedule) {
        self.schedule = schedule
        let width: CGFloat = 300
        let rowHeight: CGFloat = 92
        let names = ["Morning", "Evening"]
        let height = 30 + rowHeight * CGFloat(schedule.ranges.count)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        useSchedule.state = schedule.isEnabled ? .on : .off
        useSchedule.target = self
        useSchedule.action = #selector(useScheduleChanged)
        useSchedule.frame = NSRect(x: 0, y: height - 24, width: width, height: 20)
        addSubview(useSchedule)

        for (i, range) in schedule.ranges.enumerated() {
            let row = RangeRow(title: i < names.count ? names[i] : "Range \(i + 1)", range: range, width: width)
            row.frame.origin = NSPoint(x: 0, y: height - 30 - rowHeight * CGFloat(i + 1))
            row.onChange = { [weak self] in self?.schedule.ranges[i] = $0 }
            addSubview(row)
            rows.append(row)
        }
        updateEnabled()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func useScheduleChanged() {
        schedule.isEnabled = useSchedule.state == .on
        updateEnabled()
    }

    private func updateEnabled() {
        for row in rows { row.isAvailable = schedule.isEnabled }
    }
}

/// One time range: a checkbox with its name, "Logo on 18:00   Logo off 00:00", and the slider.
@MainActor
private final class RangeRow: NSView {
    var onChange: ((LidLightSchedule.Range) -> Void)?
    var isAvailable = true { didSet { updateEnabled() } }

    private var range: LidLightSchedule.Range
    private let toggle: NSButton
    private let times = NSTextField(labelWithString: "")
    private let slider: RangeSlider

    init(title: String, range: LidLightSchedule.Range, width: CGFloat) {
        self.range = range
        toggle = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        slider = RangeSlider(frame: NSRect(x: 0, y: 0, width: width, height: 44))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 92))

        toggle.state = range.isEnabled ? .on : .off
        toggle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        toggle.target = self
        toggle.action = #selector(toggled)
        toggle.frame = NSRect(x: 0, y: 66, width: width, height: 20)
        addSubview(toggle)

        times.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        times.alignment = .center
        times.frame = NSRect(x: 0, y: 44, width: width, height: 18)
        addSubview(times)

        slider.lower = range.start
        slider.upper = range.end
        slider.onChange = { [weak self] lower, upper in
            guard let self else { return }
            self.range.start = lower
            self.range.end = upper
            self.updateTimes()
            self.onChange?(self.range)
        }
        addSubview(slider)
        updateTimes()
        updateEnabled()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func toggled() {
        range.isEnabled = toggle.state == .on
        updateEnabled()
        onChange?(range)
    }

    private func updateTimes() {
        times.stringValue = "Logo on  \(LidLightSchedule.format(minute: range.start))      Logo off  \(LidLightSchedule.format(minute: range.end))"
    }

    private func updateEnabled() {
        toggle.isEnabled = isAvailable
        let active = isAvailable && range.isEnabled
        slider.isEnabled = active
        times.textColor = active ? .labelColor : .tertiaryLabelColor
    }
}

/// A horizontal slider over the day, 00 to 24, with two handles. The part between them, when
/// the logo is lit, is drawn in the accent colour.
@MainActor
private final class RangeSlider: NSView {
    static let step = 15
    var lower = 0 { didSet { needsDisplay = true } }
    var upper = LidLightSchedule.minutesPerDay { didSet { needsDisplay = true } }
    var isEnabled = true { didSet { needsDisplay = true } }
    var onChange: ((Int, Int) -> Void)?

    private enum Handle { case lower, upper }
    private var dragging: Handle?
    private let inset: CGFloat = 12
    private let trackY: CGFloat = 30
    private let knobRadius: CGFloat = 9

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var trackWidth: CGFloat { bounds.width - inset * 2 }

    private func x(for minute: Int) -> CGFloat {
        inset + trackWidth * CGFloat(minute) / CGFloat(LidLightSchedule.minutesPerDay)
    }

    private func minute(for x: CGFloat) -> Int {
        let fraction = min(max((x - inset) / trackWidth, 0), 1)
        let raw = Double(fraction) * Double(LidLightSchedule.minutesPerDay)
        return Int((raw / Double(Self.step)).rounded()) * Self.step
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        // The track.
        let track = NSBezierPath(roundedRect: NSRect(x: inset, y: trackY - 3, width: trackWidth, height: 6),
                                 xRadius: 3, yRadius: 3)
        NSColor.tertiaryLabelColor.withAlphaComponent(0.5 * alpha).setFill()
        track.fill()
        // The lit part.
        let lit = NSRect(x: x(for: lower), y: trackY - 4, width: x(for: upper) - x(for: lower), height: 8)
        NSColor.controlAccentColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: lit, xRadius: 4, yRadius: 4).fill()

        // Ticks and hour labels.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(alpha),
        ]
        for hour in stride(from: 0, through: 24, by: 6) {
            let tx = x(for: hour * 60)
            NSColor.secondaryLabelColor.withAlphaComponent(0.6 * alpha).setFill()
            NSRect(x: tx - 0.5, y: trackY - 16, width: 1, height: 4).fill()
            let label = String(format: "%02d", hour) as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: tx - size.width / 2, y: 0), withAttributes: attributes)
        }

        // The handles: a ring in the accent colour around a dark centre, as in the menu's dialogs.
        for minute in [lower, upper] {
            let center = NSPoint(x: x(for: minute), y: trackY)
            let outer = NSRect(x: center.x - knobRadius, y: center.y - knobRadius,
                               width: knobRadius * 2, height: knobRadius * 2)
            NSColor.controlAccentColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: outer).fill()
            NSColor(white: 0.12, alpha: 1).setFill()
            NSBezierPath(ovalIn: outer.insetBy(dx: 3, dy: 3)).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        let toLower = abs(point.x - x(for: lower))
        let toUpper = abs(point.x - x(for: upper))
        // With both handles in one place, the drag's direction picks which one moves.
        if toLower == toUpper {
            dragging = point.x < x(for: lower) ? .lower : .upper
        } else {
            dragging = toLower < toUpper ? .lower : .upper
        }
        move(to: point.x)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, dragging != nil else { return }
        move(to: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) { dragging = nil }

    private func move(to x: CGFloat) {
        let m = minute(for: x)
        switch dragging {
        case .lower?: lower = min(m, upper)
        case .upper?: upper = max(m, lower)
        case nil: return
        }
        onChange?(lower, upper)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        "Logo on \(LidLightSchedule.format(minute: lower)), off \(LidLightSchedule.format(minute: upper))"
    }
}
