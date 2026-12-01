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
    NSApp.activate(ignoringOtherApps: true)
    PetDialog(title, message:error.localizedDescription, buttons:[L10n.text(.app,"nativeControls.showError.button")],
              symbol:"exclamationmark.triangle").runModal()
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
private final class MaterialDecoration<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}
final class BubbleBackgroundView: NSView {
    static let cornerRadius:CGFloat = 14
    let body = NSView()
    private let surface = NSView()
    private let edge = MaterialDecoration(rootView:GlassEdgeHighlight(cornerRadius:BubbleBackgroundView.cornerRadius))
    private static func backing() -> NSView {
        let host = MaterialDecoration(rootView:RoundedRectangle(cornerRadius:cornerRadius).fill(Color(nsColor:.windowBackgroundColor)))
        host.sizingOptions = []
        return host
    }
    private let ordinary = BubbleBackgroundView.backing(), glassBacking = BubbleBackgroundView.backing()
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
        edge.sizingOptions = []; edge.autoresizingMask = [.width,.height]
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
            glassBacking.alphaValue = preferences.bool("glassFollowsSystem") ? 0 : CGFloat(preferences.number("glassOpacity"))
            setGlassContent(true)
        }
        #endif
        let animate = preferences.bool("bubbleMotion") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window?.isVisible == true
        if next == targetOpacity && fade != nil && animate {return}
        fade?.invalidate(); fade = nil; targetOpacity = next
        guard animate, ordinary.alphaValue != next else {ordinary.alphaValue = next; finishMaterial(); return}
        let from = ordinary.alphaValue, started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval:1.0/60,repeats:true) { [weak self] timer in
            guard let self else {timer.invalidate(); return}
            let t = min(1,(ProcessInfo.processInfo.systemUptime-started)/0.16)
            let eased = 1-pow(1-t,3)
            self.ordinary.alphaValue = from+(next-from)*eased
            if t >= 1 {timer.invalidate(); self.fade = nil; self.finishMaterial()}
        }
        fade = timer; RunLoop.main.add(timer,forMode:.common)
    }
    private func finishMaterial() {
        // 实色衬底先铺满，再把同一内容容器移回普通根视图。
        ordinary.alphaValue = targetOpacity; ordinary.displayIfNeeded()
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
