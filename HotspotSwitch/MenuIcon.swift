import AppKit

enum MenuIcon {
    case inactive, active, unknown

    // A pending timer or a task signal alone is not proof of protection.
    // SleepDisabled includes settings owned by other apps or the user.
    init(power: PowerSnapshot) {
        if power.disabled == true || power.idleProtectionActive { self = .active }
        else if power.disabled == false { self = .inactive }
        else { self = .unknown }
    }

    var label: String {
        let state: String
        switch self {
        case .active: state = L("Keeping Mac awake")
        case .inactive: state = L("Sleep allowed")
        case .unknown: state = L("Check power status")
        }
        return "KEEP MOVING AND CODE ON · " + state
    }

    func image() -> NSImage {
        // Draw in points at the menu bar's backing scale so the link stays crisp.
        let icon = NSImage(size: NSSize(width: 24, height: 18), flipped: true) { _ in
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
            NSColor.black.set()

            let lid = NSBezierPath()
            lid.move(to: p(2.5, 15))
            lid.line(to: p(2.5, 3))
            lid.curve(to: p(4, 1.5), controlPoint1: p(2.5, 2.1), controlPoint2: p(3.1, 1.5))
            lid.line(to: p(20, 1.5))
            lid.curve(to: p(21.5, 3), controlPoint1: p(20.9, 1.5), controlPoint2: p(21.5, 2.1))
            lid.line(to: p(21.5, 15))
            lid.lineWidth = 1.2
            lid.stroke()

            let base = NSBezierPath()
            base.move(to: p(0, 15))
            base.line(to: p(9.5, 15))
            base.line(to: p(10.25, 15.75))
            base.line(to: p(13.75, 15.75))
            base.line(to: p(14.5, 15))
            base.line(to: p(24, 15))
            base.curve(to: p(22, 17), controlPoint1: p(24, 16.3), controlPoint2: p(23.25, 17))
            base.line(to: p(2, 17))
            base.curve(to: p(0, 15), controlPoint1: p(0.75, 17), controlPoint2: p(0, 16.3))
            base.fill()

            if self == .active {
                // Cut the check out of the template so it works on any background.
                lid.close()
                lid.windingRule = .evenOdd
                lid.move(to: p(6.5, 8.5))
                lid.line(to: p(8, 7))
                lid.line(to: p(10.5, 9.5))
                lid.line(to: p(16, 4))
                lid.line(to: p(17.5, 5.5))
                lid.line(to: p(10.5, 12.5))
                lid.close()
                lid.fill()
                return true
            }

            let arcs = NSBezierPath()
            arcs.lineWidth = 1.5
            arcs.lineCapStyle = .round
            arcs.move(to: p(6.85, 6.1))
            arcs.curve(to: p(17.15, 6.1), controlPoint1: p(9.5, 3.3), controlPoint2: p(14.5, 3.3))
            arcs.move(to: p(8.72, 7.85))
            arcs.curve(to: p(15.28, 7.85), controlPoint1: p(10.46, 6.05), controlPoint2: p(13.54, 6.05))
            arcs.stroke()

            // Both links share one center stroke to keep their counters open at 1x.
            let links = NSBezierPath()
            links.lineWidth = 1.04
            links.lineCapStyle = .round
            links.move(to: p(9.25, 12.5))
            links.curve(to: p(9.75, 9.75), controlPoint1: p(7.4, 12.15), controlPoint2: p(7.65, 9.75))
            links.line(to: p(12.15, 9.75))
            links.curve(to: p(12.15, 11.65), controlPoint1: p(13.5, 9.75), controlPoint2: p(13.5, 11.65))
            links.line(to: p(11.85, 11.65))
            links.curve(to: p(11.85, 13.55), controlPoint1: p(10.5, 11.65), controlPoint2: p(10.5, 13.55))
            links.line(to: p(14.25, 13.55))
            links.curve(to: p(14.75, 10.8), controlPoint1: p(16.35, 13.55), controlPoint2: p(16.6, 11.15))
            links.stroke()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = label
        return icon
    }
}
