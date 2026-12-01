import SwiftUI

final class BubbleAction: ObservableObject {
    @Published var title: String
    @Published var isEnabled = true
    @Published var prominent = false
    @Published var font = NSFont.systemFont(ofSize:13)
    var isHidden = false, acceptsKeyboardActivation = true
    var semanticColor: NSColor?, image: NSImage?, accessibilityTitle: String?, hoverHelp: String?
    var callback: () -> Void
    init(_ title:String, _ callback:@escaping () -> Void) { self.title = title; self.callback = callback }
    func emphasize(_ enabled:Bool = true) { if prominent != enabled { prominent = enabled } }
    func perform() { if isEnabled && !isHidden { callback() } }
    var intrinsicContentSize: CGSize {
        let ratio = font.pointSize/13
        let text = (title as NSString).size(withAttributes:[.font:font])
        let icon = image == nil ? 0 : font.pointSize+3
        return CGSize(width:ceil(text.width+icon+(icon > 0 && !title.isEmpty ? 6*ratio : 0)+24*ratio),
                      height:ceil(max(28*ratio,max(text.height,icon)+10*ratio)))
    }
}

struct BubbleActionControl: View {
    @ObservedObject var action: BubbleAction
    var body: some View {
        Group {
            if action.acceptsKeyboardActivation { button } else { button.focusable(false) }
        }.disabled(!action.isEnabled)
            .accessibilityLabel(action.accessibilityTitle ?? action.title).help(action.hoverHelp ?? "")
    }
    @ViewBuilder private var button: some View {
        let label = HStack(spacing:4) {
            if let image = action.image {
                Image(nsImage:image).renderingMode(image.isTemplate ? .template : .original).resizable().scaledToFit().frame(width:action.font.pointSize+3,height:action.font.pointSize+3)
            }
            if !action.title.isEmpty { Text(action.title) }
        }.font(Font(action.font)).frame(maxWidth:.infinity,maxHeight:.infinity)
        if action.prominent || action.semanticColor != nil {
            Button(action:action.perform) { label }.buttonStyle(PetFilledButtonStyle(semantic:action.semanticColor))
        } else { Button(action:action.perform) { label }.buttonStyle(BubbleSecondaryButtonStyle()) }
    }
}

private struct BubbleSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let fill = !enabled ? 0.06 : configuration.isPressed ? 0.23 : hovered ? 0.18 : 0.12
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .foregroundStyle(Color(nsColor: enabled ? .labelColor : .disabledControlTextColor))
            .background(Color(nsColor:.labelColor).opacity(fill), in: shape)
            .overlay { if contrast == .increased { shape.strokeBorder(.secondary, lineWidth: 1) } }
            .contentShape(shape).onHover { hovered = $0 }
    }
}

struct PetCloseButton: View {
    var size: CGFloat = 13
    let action: () -> Void
    var body: some View {
        Button(action:action) { Image(systemName:"xmark").font(.system(size:size)).frame(maxWidth:.infinity,maxHeight:.infinity) }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .accessibilityLabel(L10n.text(.tasks,"bubble.render.accessibilityDescription"))
    }
}

struct PetFilledButtonStyle: ButtonStyle {
    var semantic: NSColor?
    @Environment(\.petAccentColor) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        let appearance = NSAppearance(named:scheme == .dark ? .darkAqua : .aqua)!
        let base = semantic ?? NSColor(accent)
        var fill = base, ink = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            if !enabled { fill = .controlBackgroundColor; ink = .disabledControlTextColor }
            else if let semantic {
                fill = NSColor.controlBackgroundColor.blended(withFraction:configuration.isPressed ? 0.26 : hovering ? 0.20 : 0.13, of:semantic)!
                ink = AppAccent.foregroundColor(semantic,for:appearance,increasedContrast:contrast == .increased,backgroundColor:fill)
            } else {
                fill = base.blended(withFraction:configuration.isPressed ? 0.15 : hovering ? 0.08 : 0,of:configuration.isPressed ? .black : .white) ?? base
                ink = AppAccent.textColor(on:fill)
            }
        }
        return configuration.label.foregroundStyle(Color(nsColor:ink))
            .background(Color(nsColor:fill),in:RoundedRectangle(cornerRadius:7))
            .contentShape(Rectangle()).onHover { hovering = $0 }
    }
}
