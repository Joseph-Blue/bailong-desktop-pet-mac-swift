import SwiftUI

struct InlineDisclosure: View {
    let title: String
    let font: NSFont
    let expanded: Bool
    let accessibilityTitle: String
    let toggle: () -> Void
    static func inset(for font: NSFont) -> CGFloat { round(6 * max(0.85, font.pointSize / 12)) }

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(title).font(Font(font)).fixedSize(horizontal: false, vertical: true)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: max(9, font.pointSize * 0.78), weight: .semibold))
                    .foregroundStyle(.secondary).alignSymbol(to: font)
            }
            .padding(.horizontal, Self.inset(for: font)).padding(.vertical, 4)
        }
        .buttonStyle(DisclosureButtonStyle())
        .accessibilityLabel(L10n.text(.app, expanded ? "disclosureControl.updateAccessibility.text" :
                "disclosureControl.updateAccessibility.text.2") + accessibilityTitle)
        .contextMenu {
            Button(L10n.text(.app, "disclosureControl.copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(title.replacingOccurrences(of: "\t", with: " "), forType: .string)
            }
        }
    }
}

private struct DisclosureButtonStyle: ButtonStyle {
    @ViewState private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .background(.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
    }
}

/// TextKit reserves and positions the line occupied by the hosted SwiftUI button.
final class DisclosureControl: NSView {
    private let host = NSHostingController(rootView: AnyView(EmptyView()))
    private var title = "", font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    var expanded = false { didSet { update() } }
    var accessibilityTitle = "" { didSet { update() } }
    var onToggle: (() -> Void)?
    var textLeadingInset: CGFloat { InlineDisclosure.inset(for: font) }
    var attributedTitle: NSAttributedString { NSAttributedString(string: title, attributes: [.font: font]) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        host.view.frame = bounds
        host.view.autoresizingMask = [.width, .height]
        addSubview(host.view)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setInlineTitle(_ title: String, font: NSFont) {
        guard self.title != title || self.font != font else { return }
        self.title = title
        self.font = font
        update()
    }
    private func update() {
        host.rootView = AnyView(InlineDisclosure(title: title, font: font, expanded: expanded,
            accessibilityTitle: accessibilityTitle, toggle: { [weak self] in self?.onToggle?() }).modifier(PetAccentTint()))
    }
    func preferredSize(maxWidth: CGFloat = 10000) -> NSSize {
        let size = host.sizeThatFits(in: NSSize(width: max(1, maxWidth), height: 10000))
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }
}
