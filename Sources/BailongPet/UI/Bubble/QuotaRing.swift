import AppKit
import SwiftUI

struct QuotaRingPresentation {
    struct Window {
        let pool: String
        let name: String
        let title: String
        let percent: Double?
        let resetsAt: Date?
        let pendingReset: Bool
        let monthly: Bool
        let individual: Bool
        let minutes: Double?
        let severity: String

        init?(_ value: [String:Any]) {
            guard let pool = value["pool"] as? String, let role = value["role"] as? String else { return nil }
            self.pool = pool
            individual = role == "individualLimit"
            monthly = value["monthly"] as? Bool == true
            minutes = value["minutes"] as? Double
            severity = value["severity"] as? String ?? "unknown"
            name = value["name"] as? String ?? pool
            title = individual ? L10n.text(.usage,"presentation.overview.text.7") : QuotaPresentation.periodTitle(
                minutes:minutes, role:role, monthlyOnly:monthly)
            percent = value["remaining"] as? Double
            resetsAt = (value["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:))
            pendingReset = value["awaitingReset"] as? Bool == true
        }

        func detail(at now: Date) -> String {
            let remaining = percent.map(QuotaPresentation.remainingText) ?? L10n.text(.usage,"presentation.overview.text.3")
            let reset: String?
            if let resetsAt {
                reset = pendingReset || resetsAt <= now ? L10n.text(.usage,"quota.hover.awaitingReset")
                    : L10n.format(.usage,"quota.hover.countdown",QuotaPresentation.countdown(until:resetsAt,now:now))
            } else {
                reset = QuotaPresentation.missingResetDetail(minutes:monthly || individual ? nil : minutes,remaining:percent)
            }
            return [title + remaining, reset].compactMap { $0 }.joined(separator:"\n")
        }

        var centerDigits: String? {
            guard let percent else { return nil }
            let rounded = Int(percent.rounded())
            if rounded == 0 && percent > 0 { return "<1" }
            if rounded == 100 && percent < 100 { return ">99" }
            return String(rounded)
        }
    }

    var windows: [Window] = []
    var observed: Date?
    var error: String?
    var creditSummary: String?
    var heading: String?
    var provider: String?
    var stale = false

    init() {}
    init(frame: [String:Any]) {
        windows = (frame["windows"] as? [[String:Any]] ?? []).compactMap(Window.init)
        observed = (frame["observedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        error = frame["error"] as? String
        creditSummary = frame["creditSummary"] as? String
        heading = frame["heading"] as? String
        provider = frame["provider"] as? String
        stale = frame["stale"] as? Bool == true
    }
    var visibleWindows: [Window] {
        guard let pool = windows.first?.pool else { return [] }
        let group = windows.prefix(while: { $0.pool == pool })
        let periods = group.filter { !$0.individual }
        if periods.isEmpty { return Array(group.prefix(1)) }
        if periods.count == 2, let fiveHour = periods.firstIndex(where: { $0.minutes == 300 }) {
            return [periods[fiveHour],periods[1-fiveHour]]
        }
        if periods.count == 2, let first = periods[0].minutes, let second = periods[1].minutes, first > second {
            return [periods[1],periods[0]]
        }
        return periods
    }
    func detail(at now: Date = Date()) -> String {
        let multiple = Set(windows.map(\.pool)).count > 1
        var lines = windows.map { (multiple ? $0.name + " · " : "") + $0.detail(at:now) }
        if lines.isEmpty {
            if provider != nil { lines.append("未提供额度比例") }
            else if observed != nil { lines.append("未提供额度窗口") }
            else if error == nil { lines.append("正在查询额度") }
        }
        if let heading { lines.insert(heading,at:0) }
        if let error { lines.append(error) }
        if let creditSummary { lines.append(creditSummary) }
        if let observed {
            lines.append("")
            lines.append(L10n.format(.usage,"quota.hover.updated",observed.formatted(date:.abbreviated,time:.standard)))
        }
        return lines.joined(separator:"\n")
    }
}

private struct QuotaRingView: View {
    let state: QuotaRingPresentation
    let showDetails: () -> Void
    @Environment(\.petAccentColor) private var accent

    var body: some View {
        let rings = state.visibleWindows
        let single = rings.count == 1
        Button(action:showDetails) {
            Canvas { context, size in
                let center = CGPoint(x:size.width / 2,y:size.height / 2)
                for i in 0..<max(1,rings.count) {
                    let window = rings.isEmpty ? nil : rings[i]
                    let radius: CGFloat
                    let width: CGFloat
                    // 单环和内圈都用半径的三分之一作线宽。
                    if i == 0 && window != nil {
                        radius = single ? 15 : 11.4
                        width = radius / 3
                    } else {
                        radius = 16
                        width = window == nil ? 3.5 : 2.5
                    }
                    let circle = Path(ellipseIn:CGRect(x:center.x-radius,y:center.y-radius,width:2*radius,height:2*radius))
                    context.stroke(circle, with:.color(.black.opacity(0.72)), lineWidth:width+1.5)
                    let old = state.stale || state.error != nil || window?.pendingReset == true
                    context.stroke(circle, with:.color(.white.opacity(0.45)), style:StrokeStyle(
                        lineWidth:width, dash:window?.percent == nil || old ? [2,2] : []))
                    guard let percent = window?.percent, percent > 0 else { continue }
                    var arc = Path()
                    arc.addArc(center:center,radius:radius,startAngle:.degrees(-90),
                               endAngle:.degrees(-90 + 3.6 * percent),clockwise:false)
                    let color: Color
                    if old { color = .gray }
                    else if window?.severity == "critical" { color = .red }
                    else if window?.severity == "low" { color = .orange }
                    else { color = accent }
                    context.stroke(percent == 100 ? circle : arc, with:.color(color), style:StrokeStyle(lineWidth:width,lineCap:.butt))
                }
            }
            .frame(width:38,height:38)
            .overlay {
                if single, let window = rings.first {
                    readout(window, size:13, width:24, height:16)
                } else if rings.count == 2 {
                    VStack(spacing:0) {
                        readout(rings[0], size:10, width:15, height:10)
                        readout(rings[1], size:7.5, width:13, height:8)
                    }
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看额度")
        .accessibilityValue(state.detail())
    }

    private func readout(_ window: QuotaRingPresentation.Window, size: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        Text(verbatim:window.centerDigits ?? "–")
            .font(.system(size:size,weight:.semibold,design:.monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width:width,height:height)
            .foregroundStyle(state.stale || state.error != nil || window.pendingReset ? Color(white:0.8) : .white)
            .shadow(color:.black,radius:1)
            .shadow(color:.black.opacity(0.8),radius:1)
            .accessibilityHidden(true)
    }
}

private final class QuotaRingHost: NSHostingView<ModifiedContent<QuotaRingView,PetTheme>> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class QuotaRingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private let host: QuotaRingHost

    init(state: QuotaRingPresentation, showDetails: @escaping () -> Void) {
        host = QuotaRingHost(rootView:QuotaRingView(state:state,showDetails:showDetails).modifier(PetTheme()))
        super.init(contentRect:NSRect(x:0,y:0,width:38,height:38),styleMask:[.borderless,.nonactivatingPanel],
                   backing:.buffered,defer:false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces,.ignoresCycle,.fullScreenNone]
        contentView = host
        acceptsMouseMovedEvents = true
        host.setHoverHelp(whileInactive:true) { [weak host] in host?.rootView.content.state.detail() ?? "" }
    }

    override func orderOut(_ sender: Any?) {
        host.dismissHoverHelp()
        super.orderOut(sender)
    }

    func update(_ state: QuotaRingPresentation) {
        host.rootView = QuotaRingView(state:state,showDetails:host.rootView.content.showDetails).modifier(PetTheme())
        host.refreshVisibleHoverHelp()
    }

    static func origin(near anchor: CGRect, size: CGSize, in screen: CGRect, preferLeft: Bool, avoiding: [CGRect]) -> CGPoint {
        // 锚点来自待机轮廓。头部比下方双翼窄，环心略收进轮廓外接框。
        let inset = anchor.width * 0.06
        let right = anchor.maxX - inset
        let left = anchor.minX + inset
        let xs = preferLeft ? [left, right] : [right, left]
        let top = anchor.maxY - anchor.height * 0.16 - size.height / 2
        var fallback: CGPoint?
        for y in [top, anchor.minY] {
            for x in xs {
                let origin = CGPoint(x:x - size.width / 2,
                                     y:max(screen.minY,min(y,screen.maxY-size.height)))
                guard origin.x >= screen.minX, origin.x + size.width <= screen.maxX else { continue }
                if fallback == nil { fallback = origin }
                let rect = CGRect(origin:origin,size:size)
                if !avoiding.contains(where:rect.intersects) { return origin }
            }
        }
        return fallback ?? CGPoint(x:max(screen.minX,min(xs[0]-size.width/2,screen.maxX-size.width)),
                                   y:max(screen.minY,min(top,screen.maxY-size.height)))
    }

    func place(near anchor: CGRect, in screen: CGRect, preferLeft: Bool, avoiding: [CGRect]) {
        let origin = Self.origin(near:anchor,size:frame.size,in:screen,preferLeft:preferLeft,avoiding:avoiding)
        if frame.origin != origin { setFrameOrigin(origin) }
        if !isVisible { orderFrontRegardless() }
    }
}
