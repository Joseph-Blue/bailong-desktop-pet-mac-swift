import SwiftUI

// SDK 27 also declares a State macro. Use the SwiftUI property wrapper with the standalone command-line toolchain.
typealias ViewState<Value> = SwiftUI.State<Value>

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

struct PetAccentTint: ViewModifier {
    @ViewState private var tint = Color(nsColor: AppAccent.color)

    func body(content: Content) -> some View {
        content.tint(tint)
            .onReceive(NotificationCenter.default.publisher(for: AppAccent.didChange)) { _ in
                tint = Color(nsColor: AppAccent.color)
            }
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
