import SwiftUI

// SDK 27 also declares a State macro. Use the SwiftUI property wrapper with the standalone command-line toolchain.
typealias ViewState<Value> = SwiftUI.State<Value>

extension View {
    func alignSymbol(to font: NSFont) -> some View {
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + font.capHeight / 2 }
    }
}

/// Bridges to the application's anchored help balloon, including its delay and accessibility text.
struct HoverHelpIcon: View {
    let label: String
    let message: String
    var richMessage: NSAttributedString?
    var body: some View {
        Image(systemName:"questionmark.circle").resizable().scaledToFit().foregroundStyle(.secondary)
            .background(HoverHelpAnchor(message:message,richMessage:richMessage))
            .accessibilityLabel(label + L10n.text(.app,"hoverHelp.description")).accessibilityHint(richMessage?.string ?? message)
    }
}

struct HoverHelpAnchor: NSViewRepresentable {
    let message: String
    var richMessage: NSAttributedString?
    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context:Context) -> NSView { Anchor() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
    func updateNSView(_ anchor:NSView,context:Context) {
        if let richMessage { anchor.setHoverHelp(richMessage) } else { anchor.hoverHelp = message }
    }
    static func dismantleNSView(_ view: NSView, coordinator: ()) { view.hoverHelp = nil }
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
    static let defaultValue = Color(nsColor:.controlAccentColor)
}
private struct PetAccentForegroundKey: EnvironmentKey {
    static let defaultValue = Color(nsColor: AppAccent.foregroundColor)
}
extension EnvironmentValues {
    var petAccentForeground: Color {
        get { self[PetAccentForegroundKey.self] }
        set { self[PetAccentForegroundKey.self] = newValue }
    }
    var petAccentColor: Color {
        get { self[PetAccentKey.self] }
        set { self[PetAccentKey.self] = newValue }
    }
}

/// Publish the palette at each hosting root. Controls opt into the app tint individually.
struct PetTheme: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @ViewState private var tint = Color(nsColor: AppAccent.color)

    func body(content: Content) -> some View {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
        let ink = AppAccent.foregroundColor(NSColor(tint), for: appearance)
        content.environment(\.petAccentColor,tint)
            .environment(\.petAccentForeground, Color(nsColor: ink))
            .onReceive(NotificationCenter.default.publisher(for: AppAccent.didChange)) { _ in
                tint = Color(nsColor: AppAccent.color)
            }
    }
}

private struct PetAccentTint: ViewModifier {
    @Environment(\.petAccentColor) private var accent
    func body(content: Content) -> some View {
        content.tint(accent).accentColor(accent)
    }
}

extension View {
    func petAccentTint() -> some View { modifier(PetAccentTint()) }

    func petFormPicker() -> some View {
        pickerStyle(.menu).menuStyle(.button).buttonStyle(.bordered).labelsHidden()
            .tint(.primary)
            .overlay {
                RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    func petFormTextField() -> some View {
        textFieldStyle(.roundedBorder).petAccentTint()
    }
}

/// Keep the native button's keyboard, disabled and pressed states when choosing its resting tint.
struct PetRegularButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration).buttonStyle(.bordered)
            .tint(configuration.role == .destructive ? Color(nsColor: .systemRed) : .primary)
    }
}

struct AccentSegments<Value: Hashable>: View {
    let title: String
    let options: [(Value, String)]
    @Binding var selection: Value
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var image: ((Value) -> NSImage?)?

    init(_ title: String, options: [(Value, String)], selection: Binding<Value>,
         font: NSFont = .systemFont(ofSize: NSFont.systemFontSize), image: ((Value) -> NSImage?)? = nil) {
        self.title = title
        self.options = options
        self._selection = selection
        self.font = font
        self.image = image
    }
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.0) { value, text in
                Group {
                    if let symbol = image?(value) {
                        Label { Text(text) } icon: { Image(nsImage: symbol) }
                            .labelStyle(.titleAndIcon)
                    } else { Text(text) }
                }.tag(value)
            }
        }.pickerStyle(.segmented).petAccentTint().labelsHidden().font(Font(font))
    }
}

struct AccentSwitchControl: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }
    var body: some View { Toggle(title, isOn: $isOn).toggleStyle(.switch).petAccentTint().labelsHidden().fixedSize() }
}

struct ChatSendButton: View {
    let title: String
    let enabled: Bool
    let shortcut: String
    let font: NSFont
    let send: () -> Void

    var body: some View {
        Button(action: send) { Label(title, systemImage: "arrow.up").font(Font(font)).padding(.horizontal, 18).padding(.vertical, 5) }
            .buttonStyle(PetFilledButtonStyle()).disabled(!enabled).help(shortcut)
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

struct AccentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let ticks: Int
    let continuous: Bool
    let editingChanged: (Bool) -> Void
    @ViewState private var draft: Double?
    @ViewState private var dragging = false

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil, ticks: Int,
         continuous: Bool = true, editingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
        self.ticks = ticks
        self.continuous = continuous
        self.editingChanged = editingChanged
    }
    private var selection: Binding<Double> {
        Binding(get: { draft ?? value }, set: { raw in
            let rounded = step.map { range.lowerBound + ((raw - range.lowerBound) / $0).rounded() * $0 } ?? raw
            let next = min(range.upperBound, max(range.lowerBound, rounded))
            if dragging && !continuous { draft = next } else { value = next }
            if !dragging { editingChanged(false) }
        })
    }
    private func edit(_ active: Bool) {
        dragging = active
        if !active, let draft { value = draft; self.draft = nil }
        editingChanged(active)
    }
    private func adjust(_ amount: Double) {
        let unit = step ?? (range.upperBound - range.lowerBound) / 20
        selection.wrappedValue = value + unit * amount
    }

    @ViewBuilder private var track: some View {
        #if BAILONG_SDK_GLASS
        if #available(macOS 26.0, *), ticks > 1 {
            let spacing = (range.upperBound - range.lowerBound) / Double(ticks - 1)
            let positions: [Double] = (0..<ticks).map { range.lowerBound + Double($0) * spacing }
            Slider(value:selection, in:range, label:{ Text(title) }, ticks:{
                SliderTickContentForEach(positions, id: \.self) { value in SliderTick(value) }
            }, onEditingChanged:edit)
        } else { legacyTrack }
        #else
        legacyTrack
        #endif
    }

    var body: some View {
        track.petAccentTint().labelsHidden().accessibilityLabel(title)
            .onMoveCommand { direction in
                switch direction {
                case .right, .up: adjust(1)
                case .left, .down: adjust(-1)
                default: break
                }
            }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(1)
                case .decrement: adjust(-1)
                @unknown default: break
                }
            }
    }
    private var legacyTrack: some View {
        VStack(spacing: 0) {
            Slider(value: selection, in: range, onEditingChanged: edit)
            if ticks > 1 {
                Canvas { context, size in
                    let span = max(0, size.width - 16)
                    for index in 0..<ticks {
                        let x = 8 + span * CGFloat(index) / CGFloat(ticks - 1)
                        context.fill(Path(ellipseIn: CGRect(x: x - 1, y: 0, width: 2, height: 2)), with: .foreground)
                    }
                }.frame(height: 2).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
    }
}
