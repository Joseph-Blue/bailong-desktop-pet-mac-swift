import SwiftUI

// SDK 27 also declares a State macro. Use the SwiftUI property wrapper with the standalone command-line toolchain.
typealias ViewState<Value> = SwiftUI.State<Value>

extension View {
    func alignSymbol(to font: NSFont) -> some View {
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + font.capHeight / 2 }
    }
}

/// Bridges to the application's anchored help balloon, including its delay and accessibility text.
struct HoverHelpIcon: NSViewRepresentable {
    let label: String
    let message: String
    var richMessage: NSAttributedString?

    func makeNSView(context: Context) -> NSImageView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(true)
        return icon
    }

    func updateNSView(_ icon: NSImageView, context: Context) {
        icon.setAccessibilityLabel(label + L10n.text(.app, "hoverHelp.description"))
        if let richMessage { icon.setHoverHelp(richMessage) }
        else { icon.hoverHelp = message }
    }
}

struct ReportCopyButton: View {
    let title: String
    let value: () -> String
    let didCopy: (String) -> Void
    @ViewState private var feedback: Bool?
    @ViewState private var attempt = 0

    var body: some View {
        Button {
            let text = value()
            NSPasteboard.general.clearContents()
            let success = NSPasteboard.general.setString(text, forType: .string)
            feedback = success
            attempt += 1
            if success { didCopy(text) }
        } label: {
            if let feedback {
                Label(L10n.text(.app, feedback ? "copyFeedback.copyValue.text" : "copyFeedback.copyValue.text.2"),
                      systemImage: feedback ? "checkmark" : "exclamationmark.triangle")
            } else {
                Label(title, systemImage: "doc.on.doc")
            }
        }
        .task(id: attempt) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            feedback = nil
        }
    }
}

private struct PetAccentKey: EnvironmentKey {
    static let defaultValue = Color(nsColor: NSColor.controlAccentColor)
}

private extension EnvironmentValues {
    var petAccentColor: Color {
        get { self[PetAccentKey.self] }
        set { self[PetAccentKey.self] = newValue }
    }
}

struct PetAccentTint: ViewModifier {
    @ViewState private var tint = Color(nsColor: AppAccent.color)

    func body(content: Content) -> some View {
        content.tint(tint).accentColor(tint).environment(\.petAccentColor, tint)
            .onReceive(NotificationCenter.default.publisher(for: AppAccent.didChange)) { _ in
                tint = Color(nsColor: AppAccent.color)
            }
    }
}

/// 原生分段按钮使用应用取样色，切换窗口焦点时保留当前选项。
struct AccentSegments<Value: Equatable>: NSViewRepresentable {
    let title: String
    let options: [(Value, String)]
    @Binding var selection: Value
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var image: ((Value) -> NSImage?)?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.petAccentColor) private var tint

    init(_ title: String, options: [(Value, String)], selection: Binding<Value>,
         font: NSFont = .systemFont(ofSize: NSFont.systemFontSize), image: ((Value) -> NSImage?)? = nil) {
        self.title = title
        self.options = options
        self._selection = selection
        self.font = font
        self.image = image
    }

    final class Coordinator: NSObject {
        var select: (Int) -> Void = { _ in }
        @objc func changed(_ sender: NSSegmentedControl) { select(sender.selectedSegment) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: options.map { $0.1 }, trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.segmentStyle = .rounded
        return control
    }
    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        control.controlSize = controlSize == .small ? .small : .regular
        control.font = font
        control.isEnabled = enabled
        control.selectedSegmentBezelColor = NSColor(tint)
        control.setAccessibilityLabel(title)
        if control.segmentCount != options.count { control.segmentCount = options.count }
        for (index, option) in options.enumerated() {
            control.setLabel(option.1, forSegment: index)
            if let image { control.setImage(image(option.0), forSegment: index) }
        }
        control.selectedSegment = options.firstIndex { $0.0 == selection } ?? -1
        context.coordinator.select = { index in
            if options.indices.contains(index) { selection = options[index].0 }
        }
    }
}

struct AccentSwitchControl: NSViewRepresentable {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }
    final class Coordinator: NSObject {
        var set: (Bool) -> Void = { _ in }
        @objc func changed(_ sender: NSSwitch) { set(sender.state == .on) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSSwitch {
        let control = TintedSwitch()
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        return control
    }
    func updateNSView(_ control: NSSwitch, context: Context) {
        context.coordinator.set = { isOn = $0 }
        control.setAccessibilityLabel(title)
        control.isEnabled = enabled
        if (control.state == .on) != isOn { control.state = isOn ? .on : .off }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSwitch, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    private final class TintedSwitch: NSSwitch {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self,name:AppAccent.didChange,object:nil)
            guard window != nil else {return}
            center.addObserver(self,selector:#selector(refreshAccent),name:AppAccent.didChange,object:nil)
            refreshAccent()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            if window != nil {refreshAccent()}
        }

        @objc private func refreshAccent() { NativeAccentTint.apply(to:self) }
    }
}

struct ChatSendButton: NSViewRepresentable {
    let title: String
    let enabled: Bool
    let shortcut: String
    let font: NSFont
    let send: () -> Void

    func makeNSView(context: Context) -> ActionButton {
        let button = ActionButton(title, send)
        button.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.extraHorizontalPadding = 24
        button.configureFlexible(font: font)
        button.keepsAccentWhenInactive = true
        button.emphasize()
        return button
    }
    func updateNSView(_ button: ActionButton, context: Context) {
        if button.font != font { button.configureFlexible(font: font) }
        if button.title != title {
            button.title = title
            button.invalidateIntrinsicContentSize()
            button.needsDisplay = true
        }
        button.isEnabled = enabled
        button.hoverHelp = shortcut
        button.callback = send
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ActionButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

// 持有原生文本系统、窗口锚点或专用绘制对象时保持同一视图身份。
struct NativeControl<Control: NSView>: NSViewRepresentable {
    let view: Control
    func makeNSView(context: Context) -> Control { view }
    func updateNSView(_ view: Control, context: Context) {}
}

/// Native responder or drawing primitive that fills the size proposed by its SwiftUI layout.
struct FlexibleNativeControl: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: nsView.fittingSize)
    }
}

/// 滑块的绘制、键盘步进与拖动跟踪交给 NSSlider。仅在需要预览时通知拖动起止。
final class TrackingSlider: NSSlider {
    var trackingChanged: (Bool) -> Void = { _ in }
    private(set) var trackingMouse = false

    override func mouseDown(with event: NSEvent) {
        trackingMouse = true
        trackingChanged(true)
        super.mouseDown(with: event)
        trackingMouse = false
        trackingChanged(false)
    }
}

struct AccentSlider: NSViewRepresentable {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    var ticks: Int
    var continuous = true
    var snapsToTicks = false
    var editingChanged: (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.petAccentColor) private var tint

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil, ticks: Int,
         continuous: Bool = true, snapsToTicks: Bool = false, editingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
        self.ticks = ticks
        self.continuous = continuous
        self.snapsToTicks = snapsToTicks
        self.editingChanged = editingChanged
    }

    final class Coordinator: NSObject {
        var changed: (TrackingSlider) -> Void = { _ in }
        @objc func slide(_ sender: TrackingSlider) { changed(sender) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> TrackingSlider {
        let slider = TrackingSlider()
        slider.sliderType = .linear
        slider.isVertical = false
        slider.tickMarkPosition = .below
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.slide(_:))
        return slider
    }
    func updateNSView(_ slider: TrackingSlider, context: Context) {
        slider.setAccessibilityLabel(title)
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.numberOfTickMarks = ticks
        slider.allowsTickMarkValuesOnly = snapsToTicks
        slider.trackFillColor = NSColor(tint)
        slider.isContinuous = continuous
        slider.isEnabled = enabled
        slider.trackingChanged = editingChanged
        if !slider.trackingMouse { slider.doubleValue = value }
        context.coordinator.changed = { sender in
            let raw = sender.doubleValue
            let next = step.map { ((raw - range.lowerBound) / $0).rounded() * $0 + range.lowerBound } ?? raw
            value = min(range.upperBound,max(range.lowerBound,next))
            if !sender.trackingMouse { editingChanged(false) }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TrackingSlider, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 180, height: nsView.intrinsicContentSize.height)
    }
}
