import SwiftUI

extension NSMenu {
    func showProvidedImages() {
        for item in items {
            #if BAILONG_SDK_MENU_IMAGES
            if #available(macOS 27.0, *), item.image != nil {item.preferredImageVisibility = .visible}
            #endif
            item.submenu?.showProvidedImages()
        }
    }
}

func showError(_ title: String, _ error: Error) {
    let alert = NSAlert(); alert.messageText = title; alert.informativeText = error.localizedDescription
    alert.alertStyle = .warning; alert.addButton(withTitle: L10n.text(.app,"nativeControls.showError.button"))
    alert.applyAccent(); NSApp.activate(ignoringOtherApps: true); alert.runModal()
}
func label(_ text: String, bold: Bool = false) -> NSTextField {
    let view = NSTextField(wrappingLabelWithString: text)
    view.isSelectable = false
    view.font = bold ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
    return view
}
func materialView() -> NSVisualEffectView {
    let view = NSVisualEffectView(); view.material = .popover
    view.blendingMode = .behindWindow; view.state = .active; return view
}
final class ActionButton: NSButton {
    var callback: () -> Void
    var acceptsKeyboardActivation = true
    override var acceptsFirstResponder: Bool {acceptsKeyboardActivation && super.acceptsFirstResponder}
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        acceptsKeyboardActivation && super.performKeyEquivalent(with:event)
    }
    override func keyDown(with event:NSEvent) {
        if acceptsKeyboardActivation {super.keyDown(with:event)}
    }
    private var prominent = false
    private var hovering = false
    private var hoverTracking:NSTrackingArea?
    private var flexibleLayout = false
    var extraHorizontalPadding:CGFloat = 0 {didSet {invalidateIntrinsicContentSize()}}
    var semanticColor:NSColor? {didSet {updateAccent()}}
    var keepsAccentWhenInactive = false {didSet {updateAccent()}}
    init(_ title: String, _ callback: @escaping () -> Void) {
        self.callback = callback; super.init(frame: .zero)
        self.title = title; bezelStyle = .rounded; target = self; action = #selector(invokeCallback)
        NotificationCenter.default.addObserver(self,selector:#selector(updateAccent),name:AppAccent.didChange,object:nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        if let hoverTracking {removeTrackingArea(hoverTracking)}
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
        hoverTracking = area; addTrackingArea(area); super.updateTrackingAreas()
    }
    override func mouseEntered(with event:NSEvent) {super.mouseEntered(with:event); hovering = true; needsDisplay = true}
    override func mouseExited(with event:NSEvent) {super.mouseExited(with:event); hovering = false; needsDisplay = true}
    func configureFlexible(font:NSFont) {
        flexibleLayout = true; bezelStyle = .flexiblePush; self.font = font
        symbolConfiguration = .init(pointSize:font.pointSize,weight:.regular)
        if let image,image.size != NSSize(width:iconSide,height:iconSide),let copy = image.copy() as? NSImage {
            copy.size = NSSize(width:iconSide,height:iconSide); self.image = copy
        }
        invalidateIntrinsicContentSize()
    }
    private var iconSide:CGFloat {image == nil ? 0 : (font?.pointSize ?? 13)+3}
    override var intrinsicContentSize:NSSize {
        guard flexibleLayout || (prominent && keepsAccentWhenInactive) else {return super.intrinsicContentSize}
        let font = font ?? .systemFont(ofSize:13), ratio = font.pointSize/13
        let text = imagePosition == .imageOnly ? NSSize.zero : (title as NSString).size(withAttributes:[.font:font])
        let gap:CGFloat = image != nil && text.width > 0 ? 6*ratio : 0
        return NSSize(width:ceil(text.width+iconSide+gap+(24+extraHorizontalPadding)*ratio),height:ceil(max(28*ratio,max(text.height,iconSide)+10*ratio)))
    }
    func emphasize(_ enabled: Bool = true) {prominent = enabled; updateAccent()}
    @objc private func updateAccent() {
        let nativeDefault = prominent && keyEquivalent == "\r" && !keepsAccentWhenInactive
        bezelColor = prominent && !nativeDefault ? AppAccent.color : nil
        if nativeDefault {NativeAccentTint.apply(to:self)}
        else if !contentFilters.isEmpty {contentFilters = []}
        isBordered = semanticColor == nil && !(prominent && keepsAccentWhenInactive); invalidateIntrinsicContentSize(); needsDisplay = true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if !contentFilters.isEmpty {NativeAccentTint.apply(to:self)}
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard semanticColor != nil || prominent && keepsAccentWhenInactive else {super.draw(dirtyRect); return}
        let color:NSColor, foreground:NSColor
        if let semanticColor {
            // 实色浅底，文字随系统外观提高对比；不依赖背景玻璃或仅靠颜色区分。
            let fill = NSColor.controlBackgroundColor.blended(withFraction:isHighlighted ? 0.26 : isEnabled && hovering ? 0.20 : 0.13,of:semanticColor) ?? .controlBackgroundColor
            color = fill.withAlphaComponent(isEnabled ? 1 : 0.45)
            foreground = isEnabled ? AppAccent.foregroundColor(semanticColor,for:effectiveAppearance,backgroundColor:fill) : .disabledControlTextColor
        } else if !isEnabled {
            color = NSColor.controlBackgroundColor.blended(withFraction:0.13,of:AppAccent.color) ?? .controlBackgroundColor
            foreground = .disabledControlTextColor
        } else {
            let accent = AppAccent.color
            if isHighlighted {color = accent.blended(withFraction:0.15,of:.black) ?? accent}
            else if hovering {color = accent.blended(withFraction:0.08,of:.white) ?? accent}
            else {color = accent}
            foreground = AppAccent.textColor(on:color)
        }
        color.setFill()
        let ratio = (font?.pointSize ?? 13)/13
        NSBezierPath(roundedRect:bounds.insetBy(dx:0,dy:1),xRadius:7*ratio,yRadius:7*ratio).fill()
        let attributes: [NSAttributedString.Key:Any] = [.font:font ?? NSFont.systemFont(ofSize:13),.foregroundColor:foreground]
        let size = (title as NSString).size(withAttributes:attributes)
        let iconSize = iconSide
        let iconSpace = iconSize > 0 ? iconSize+6*ratio : 0
        let start = (bounds.width-size.width-iconSpace)/2
        if let image {
            let natural = image.size
            let scale = natural.width > 0 && natural.height > 0 ? min(iconSize/natural.width,iconSize/natural.height) : 1
            let target = NSSize(width:natural.width*scale,height:natural.height*scale)
            let rect = NSRect(x:start+(iconSize-target.width)/2,y:(bounds.height-target.height)/2,width:target.width,height:target.height)
            let tinted = NSImage(size:rect.size,flipped:false) { bounds in
                image.draw(in:bounds)
                foreground.setFill(); bounds.fill(using:.sourceIn); return true
            }
            tinted.draw(in:rect)
        }
        (title as NSString).draw(at:NSPoint(x:start+iconSpace,y:(bounds.height-size.height)/2),withAttributes:attributes)
    }
    @objc func invokeCallback() { callback() }
}
class HoverIconButton: NSButton {
    var hoverCornerRadius:CGFloat?
    var horizontalPadding:CGFloat = 0 {
        didSet {
            if horizontalPadding != oldValue {invalidateIntrinsicContentSize(); needsDisplay = true}
        }
    }
    private var tracking: NSTrackingArea?
    private var hovering = false
    init(symbol:String,label:String) {
        super.init(frame:.zero)
        title = ""; image = NSImage(systemSymbolName:symbol,accessibilityDescription:label)
        imagePosition = .imageOnly; isBordered = false; contentTintColor = .secondaryLabelColor
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) {fatalError()}
    // 胶囊以完整点击范围参与布局，避免系统边框对齐补偿把圆角移到容器外。
    override var alignmentRectInsets:NSEdgeInsets {hoverCornerRadius == nil ? super.alignmentRectInsets : NSEdgeInsets()}
    var contentBounds:NSRect {bounds.insetBy(dx:min(horizontalPadding,bounds.width/2),dy:0)}
    override var intrinsicContentSize:NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width:size.width+2*horizontalPadding,height:size.height)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {true}
    override func updateTrackingAreas() {
        if let tracking {removeTrackingArea(tracking)}
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area); tracking = area; super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) {hovering = true; needsDisplay = true}
    override func mouseExited(with event: NSEvent) {hovering = false; needsDisplay = true}
    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted {
            NSColor.secondaryLabelColor.withAlphaComponent(isHighlighted ? 0.24 : 0.14).setFill()
            let rect = bounds.insetBy(dx:1,dy:1)
            if let radius = hoverCornerRadius {NSBezierPath(roundedRect:rect,xRadius:radius,yRadius:radius).fill()}
            else {
                let side = max(0,min(rect.width,rect.height))
                let circle = NSRect(x:rect.midX-side/2,y:rect.midY-side/2,width:side,height:side)
                NSBezierPath(ovalIn:circle).fill()
            }
        }
        if horizontalPadding > 0,let cell {cell.draw(withFrame:contentBounds,in:self)}
        else {super.draw(dirtyRect)}
    }
}
final class BubbleCloseButton: HoverIconButton {
    // 无边框图标的布局边界就是实际按钮边界，避免继承 bezel 的对齐补偿。
    override var alignmentRectInsets:NSEdgeInsets {NSEdgeInsets(top:0,left:0,bottom:0,right:0)}
    var onClose:() -> Void = {}
    init() {
        super.init(symbol:"xmark",label:L10n.text(.tasks,"bubble.render.accessibilityDescription"))
        target = self; action = #selector(closeBubble)
    }
    required init?(coder:NSCoder) {fatalError()}
    @objc private func closeBubble() {onClose()}
}
final class TopDownView: NSView {override var isFlipped: Bool {true}}

class ContentCursorPanel:NSPanel {
    var tracksContentCursor = false
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        TextContextMenu.performKeyEquivalent(event,in:self) || super.performKeyEquivalent(with:event)
    }
    override func sendEvent(_ event:NSEvent) {
        super.sendEvent(event)
        guard [.mouseMoved,.mouseEntered,.cursorUpdate,.scrollWheel,.leftMouseUp].contains(event.type) else {return}
        // AppKit 分发完成后再确定光标，输入能力与链接悬停互不依赖。
        refreshContentCursor()
    }
    func refreshContentCursor() {
        guard tracksContentCursor,isVisible,let contentView,
              NSWindow.windowNumber(at:NSEvent.mouseLocation,belowWindowWithWindowNumber:0) == windowNumber else {return}
        let point = contentView.convert(convertPoint(fromScreen:NSEvent.mouseLocation),from:nil)
        let interior = styleMask.contains(.resizable) ? contentView.bounds.insetBy(dx:6,dy:6) : contentView.bounds
        guard interior.contains(point) else {return}
        LinkAppearance.cursor(at:point,in:contentView).set()
    }
}
class PetWindow:ContentCursorPanel {
    var allowsInput = false
    override var canBecomeKey:Bool {allowsInput}
    override var canBecomeMain:Bool {false}
}
// 正文与衬底保持同一视图树；玻璃通过 contentView 为其中的内容提供原生适配。
private final class BubbleBackingView: NSView {
    var opacity:CGFloat = 1 {didSet {if oldValue != opacity {needsDisplay = true}}}
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.cornerRadius = BubbleBackgroundView.cornerRadius
    }
    required init?(coder:NSCoder) {fatalError()}
    override var wantsUpdateLayer:Bool {true}
    override func updateLayer() {
        layer?.backgroundColor = AppAppearance.resolvedColor(.windowBackgroundColor.withAlphaComponent(opacity),for:effectiveAppearance)
    }
    override func viewDidChangeEffectiveAppearance() {super.viewDidChangeEffectiveAppearance(); needsDisplay = true}
}
final class BubbleBackgroundView: NSView {
    static let cornerRadius:CGFloat = 14
    let body = NSView()
    private let surface = NSView()
    private let edge = GlassEdgeHighlight()
    private let ordinary = BubbleBackingView(), glassBacking = BubbleBackingView()
    private var glass: NSView?
    private var usesGlassContent = false
    private var fade: Timer?
    private var targetOpacity: CGFloat = 1
    private var cursorTracking:NSTrackingArea?
    private let preferences: PetPreferences
    init(preferences: PetPreferences = .shared, clipsToRoundedBounds:Bool = false) {
        self.preferences = preferences
        super.init(frame:.zero)
        if clipsToRoundedBounds {
            // 玻璃与正文共用最终圆角，四角保留透明。
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.cornerRadius = Self.cornerRadius
            layer?.masksToBounds = true
        }
        addSubview(surface)
        for view in [glassBacking,ordinary,body] {
            surface.addSubview(view); view.autoresizingMask = [.width,.height]
        }
        surface.autoresizingMask = [.width,.height]
        edge.cornerRadius = Self.cornerRadius; edge.autoresizingMask = [.width,.height]
        edge.isHidden = true; addSubview(edge)
        NotificationCenter.default.addObserver(self,selector:#selector(preferencesChanged(_:)),name:PetPreferences.didChange,object:preferences)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(updateMaterial),name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        updateMaterial()
    }
    required init?(coder:NSCoder) {fatalError()}
    private func setGlassContent(_ enabled:Bool) {
        guard enabled != usesGlassContent else {return}
        #if BAILONG_SDK_GLASS
        if #available(macOS 26.0, *),let effect = glass as? NSGlassEffectView {
            let host = window
            let responder = host?.firstResponder as? NSView
            let contentResponder = responder.flatMap {$0.isDescendant(of:surface) ? $0 : nil}
            if enabled {
                effect.isHidden = false
                effect.contentView = surface
            } else {
                effect.contentView = nil
                surface.translatesAutoresizingMaskIntoConstraints = true
                addSubview(surface)
                effect.isHidden = true
            }
            usesGlassContent = enabled
            surface.frame = bounds
            // 只恢复本窗原有的内容焦点，不激活应用或把窗口变为 key。
            if let host,let contentResponder,host.firstResponder !== contentResponder {
                host.makeFirstResponder(contentResponder)
            }
        }
        #endif
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTracking {removeTrackingArea(cursorTracking); self.cursorTracking = nil}
        guard let panel = window as? ContentCursorPanel,panel.tracksContentCursor else {return}
        // 非激活气泡仍接收移动事件；activeAlways 不会发送 cursorUpdate。
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area); cursorTracking = area
        panel.refreshContentCursor()
    }
    override func mouseExited(with event:NSEvent) {
        super.mouseExited(with:event)
        if let cursorTracking,event.trackingArea === cursorTracking {NSCursor.arrow.set()}
    }
    override var isOpaque: Bool {false}
    @objc private func preferencesChanged(_ note: Notification) {
        let keys = note.userInfo?["keys"] as? [String] ?? []
        if !Set(keys).isDisjoint(with:["bubbleMaterial","glassFollowsSystem","glassOpacity","bubbleMotion"]) {updateMaterial()}
    }
    @objc private func updateMaterial() {
        let enabled = preferences.usesGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let next: CGFloat = enabled ? 0 : 1
        // 高光仅参与绘制，不跟随 key 状态，也不获取鼠标或键盘焦点。
        edge.isHidden = !enabled
        #if BAILONG_SDK_GLASS
        if #available(macOS 26.0, *), enabled {
            if glass == nil {
                let effect = NSGlassEffectView(frame:bounds)
                effect.autoresizingMask = [.width,.height]; effect.cornerRadius = Self.cornerRadius
                addSubview(effect,positioned:.below,relativeTo:surface); glass = effect
            }
            let effect = glass as! NSGlassEffectView
            effect.style = preferences.bool("glassFollowsSystem") ? .regular : .clear
            glassBacking.opacity = preferences.bool("glassFollowsSystem") ? 0 : CGFloat(preferences.number("glassOpacity"))
            setGlassContent(true)
        }
        #endif
        let animate = preferences.bool("bubbleMotion") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window?.isVisible == true
        if next == targetOpacity && fade != nil && animate {return}
        fade?.invalidate(); fade = nil; targetOpacity = next
        guard animate, ordinary.opacity != next else {ordinary.opacity = next; finishMaterial(); return}
        let from = ordinary.opacity, started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval:1.0/60,repeats:true) { [weak self] timer in
            guard let self else {timer.invalidate(); return}
            let t = min(1,(ProcessInfo.processInfo.systemUptime-started)/0.16)
            let eased = 1-pow(1-t,3)
            self.ordinary.opacity = from+(next-from)*eased
            if t >= 1 {timer.invalidate(); self.fade = nil; self.finishMaterial()}
        }
        fade = timer; RunLoop.main.add(timer,forMode:.common)
    }
    private func finishMaterial() {
        // 实色衬底先铺满，再把同一内容容器移回普通根视图。
        ordinary.opacity = targetOpacity; ordinary.displayIfNeeded()
        if targetOpacity == 1 {setGlassContent(false)}
        window?.invalidateShadow()
    }
    override func layout() {
        super.layout(); glass?.frame = bounds; surface.frame = bounds; edge.frame = bounds
        for view in [glassBacking,ordinary,body] {view.frame = surface.bounds}
    }
    deinit {fade?.invalidate(); NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self)}
}
// 选项是静态信息，不使用 NSButton，也不注册点击、悬停或键盘焦点。
enum TaskQuestionLayout {
    static func document(_ questions:[TaskQuestion],width:CGFloat,scale:CGFloat,fontSize:CGFloat) -> NSView {
        let bodyFont = Font.system(size: fontSize, weight: .medium)
        let detailFont = Font.system(size: max(10 * scale,fontSize - 2 * scale))
        let content = VStack(alignment: .leading, spacing: 16 * scale) {
            ForEach(questions.indices, id: \.self) { index in
                let question = questions[index]
                VStack(alignment: .leading, spacing: 8 * scale) {
                    Text(question.prompt).font(bodyFont)
                    ForEach(question.options.indices, id: \.self) { index in
                        let option = question.options[index]
                        HStack(alignment: .firstTextBaseline, spacing: 6 * scale) {
                            Text(String(index+1)).font(detailFont).foregroundStyle(.secondary)
                                .frame(width: 18 * scale, alignment: .leading)
                            VStack(alignment: .leading, spacing: 4 * scale) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(option.title).font(bodyFont)
                                    Spacer(minLength: 0)
                                    if option.recommended {
                                        Text(L10n.text(.tasks,"nativeControls.badge")).font(detailFont).foregroundStyle(Color(nsColor: AppAccent.foregroundColor))
                                    }
                                }
                                if let detail = option.detail, !detail.isEmpty {
                                    Text(detail).font(detailFont).foregroundStyle(.secondary)
                                }
                            }
                        }.padding(10 * scale).background(.quaternary, in: RoundedRectangle(cornerRadius: 6 * scale))
                    }
                }
            }
        }.frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        let host = NSHostingView(rootView: content)
        host.setFrameSize(host.fittingSize)
        return host
    }
}
