import SwiftUI
import ObjectiveC

private var hoverHelpKey: UInt8 = 0

extension NSView {
    var hoverHelp: String? {
        get {(objc_getAssociatedObject(self,&hoverHelpKey) as? HoverHelpTarget)?.text}
        set {setHoverHelp(newValue)}
    }
    func setHoverHelp(_ text:String?,when shouldShow:(() -> Bool)? = nil) {
        setHoverHelp(text,styled:nil,when:shouldShow)
    }
    func setHoverHelp(_ text:NSAttributedString,when shouldShow:(() -> Bool)? = nil) {
        let accessibleText = text.string.replacingOccurrences(of:"\u{FFFC} ",with:"")
            .replacingOccurrences(of:"\u{FFFC}\t",with:"")
        setHoverHelp(accessibleText,styled:text,when:shouldShow)
    }
    func setHoverHelp(whileInactive: Bool, textAtHover: @escaping () -> String) {
        let old = objc_getAssociatedObject(self,&hoverHelpKey) as? HoverHelpTarget
        old?.detach()
        toolTip = nil
        let target = HoverHelpTarget(view:self,text:"",styled:nil,shouldShow:nil)
        target.textAtHover = textAtHover
        target.whileInactive = whileInactive
        objc_setAssociatedObject(self,&hoverHelpKey,target,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    func dismissHoverHelp() {
        if let target = objc_getAssociatedObject(self,&hoverHelpKey) as? HoverHelpTarget {
            HoverHelpPresenter.shared.leave(target)
        }
    }
    func refreshVisibleHoverHelp() {
        if let target = objc_getAssociatedObject(self,&hoverHelpKey) as? HoverHelpTarget {
            HoverHelpPresenter.shared.refresh(target)
        }
    }
    private func setHoverHelp(_ text:String?,styled:NSAttributedString?,when shouldShow:(() -> Bool)?) {
        let old = objc_getAssociatedObject(self,&hoverHelpKey) as? HoverHelpTarget
        if old?.text == text,old?.styled == styled {
            old?.shouldShow = shouldShow
            return
        }
        old?.detach()
        toolTip = nil
        setAccessibilityHelp(text)
        let target = text.flatMap {$0.isEmpty ? nil : HoverHelpTarget(view:self,text:$0,styled:styled,shouldShow:shouldShow)}
        objc_setAssociatedObject(self,&hoverHelpKey,target,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

extension NSLayoutManager {
    func hasTruncatedText(in container:NSTextContainer) -> Bool {
        ensureLayout(for:container)
        let glyphs = glyphRange(for:container)
        if NSMaxRange(glyphs) < numberOfGlyphs {return true}
        guard glyphs.length > 0 else {return false}
        return truncatedGlyphRange(inLineFragmentForGlyphAt:NSMaxRange(glyphs)-1).location != NSNotFound
    }
}

private final class HoverHelpTarget: NSResponder {
    weak var view: NSView?
    let text: String
    let styled: NSAttributedString?
    var textAtHover: (() -> String)?
    var whileInactive = false
    var shouldShow:(() -> Bool)?
    private var area: NSTrackingArea!
    init(view:NSView,text:String,styled:NSAttributedString?,shouldShow:(() -> Bool)?) {
        self.view = view; self.text = text; self.styled = styled; self.shouldShow = shouldShow
        super.init()
        area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.inVisibleRect,.activeAlways],owner:self,userInfo:nil)
        view.addTrackingArea(area)
    }
    required init?(coder:NSCoder) {fatalError()}
    deinit {HoverHelpPresenter.shared.leave(self)}
    func detach() {
        if let area {view?.removeTrackingArea(area)}
        HoverHelpPresenter.shared.leave(self)
    }
    override func mouseEntered(with event:NSEvent) {HoverHelpPresenter.shared.enter(self)}
    override func mouseExited(with event:NSEvent) {HoverHelpPresenter.shared.leave(self)}
}

// 公开 AppKit panel／tracking API 控制应用自有提示的时长，不改系统 tooltip 私有参数。
private final class HoverHelpPresenter {
    static let shared = HoverHelpPresenter()
    private let panel = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    private let host = NSHostingController(rootView:AnyView(EmptyView()))
    private weak var target: HoverHelpTarget?
    private var pending: DispatchWorkItem?
    private var generation = 0
    private var dismissMonitor: Any?
    private var notifications = [NSObjectProtocol]()
    private init() {
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = true; panel.ignoresMouseEvents = true; panel.level = .statusBar
        panel.hidesOnDeactivate = true; panel.animationBehavior = .none
        host.sizingOptions = []
        panel.contentViewController = host
        dismissMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown,.keyDown,.scrollWheel,.leftMouseDragged]) { [weak self] event in
            self?.dismiss(); return event
        }
        for name in [NSWindow.willCloseNotification,NSWindow.didMiniaturizeNotification,NSWindow.didResignKeyNotification,NSApplication.didResignActiveNotification,NSMenu.didBeginTrackingNotification] {
            notifications.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
                if self?.target?.whileInactive == true &&
                    (note.name == NSWindow.didResignKeyNotification || note.name == NSApplication.didResignActiveNotification) { return }
                self?.dismiss()
            })
        }
    }
    func enter(_ next:HoverHelpTarget) {
        dismiss(); target = next
        let job = DispatchWorkItem { [weak self,weak next] in
            guard let self,let next,self.target === next,let view = next.view,let window = view.window,
                  window.isVisible,!view.isHiddenOrHasHiddenAncestor else {return}
            let point = window.convertPoint(fromScreen:NSEvent.mouseLocation)
            guard view.visibleRect.contains(view.convert(point,from:nil)),next.shouldShow?() ?? true else {return}
            self.show(next,window:window)
        }
        pending = job; DispatchQueue.main.asyncAfter(deadline:.now()+0.2,execute:job)
    }
    func leave(_ previous:HoverHelpTarget) {if target === previous {dismiss()}}
    func refresh(_ help:HoverHelpTarget) {
        guard target === help, panel.isVisible, pending == nil, let window = help.view?.window, window.isVisible else { return }
        show(help,window:window)
    }
    private func show(_ help:HoverHelpTarget,window:NSWindow) {
        generation += 1; pending = nil
        panel.hidesOnDeactivate = !help.whileInactive
        let text = help.textAtHover?() ?? help.text
        panel.appearance = window.effectiveAppearance
        let mouse = NSEvent.mouseLocation
        guard let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let font = NSFont.systemFont(ofSize:11)
        let attributes: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:NSColor.labelColor]
        let value: NSAttributedString
        if let styled = help.styled { value = styled }
        else if text.contains("\t") {
            let cells = text.components(separatedBy:"\n").map { row in
                row.components(separatedBy:"\t").map { NSAttributedString(string:$0,attributes:attributes) }
            }
            value = InlineStatusLayout.tabbedRows(cells,font:font)
        } else { value = NSAttributedString(string:text,attributes:attributes) }

        let naturalWidth = max(20,ceil(value.boundingRect(with:NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude),
            options:[.usesLineFragmentOrigin,.usesFontLeading]).width) + 4)
        func measure(_ width: CGFloat) -> NSSize {
            let body = Group {
                if help.styled != nil || text.contains("\t") {
                    SelectableTextBlock(value:value)
                } else { Text(verbatim:text).font(Font(font)).frame(maxWidth:.infinity,alignment:.leading) }
            }.frame(width:width).fixedSize(horizontal:false,vertical:true)
                .padding(.horizontal,9).padding(.vertical,6)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:6))
            host.rootView = AnyView(body)
            return host.sizeThatFits(in: NSSize(width: width + 18, height: .greatestFiniteMagnitude))
        }
        var size = measure(min(naturalWidth,520,screen.width-32))
        if size.height > screen.height-32 { size = measure(min(naturalWidth,screen.width-32)) }
        let origin = NSPoint(x:max(screen.minX,min(mouse.x+10,screen.maxX-size.width)),y:max(screen.minY,min(mouse.y-size.height-14,screen.maxY-size.height)))
        panel.setFrame(NSRect(origin:origin,size:size),display:true)
        panel.alphaValue = 1; panel.orderFrontRegardless()
    }
    private func dismiss() {
        pending?.cancel(); pending = nil; target = nil; generation += 1
        guard panel.isVisible else {return}
        let serial = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.08
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self,self.generation == serial else {return}
            self.panel.orderOut(nil)
            self.host.rootView = AnyView(EmptyView())
        }
    }
}
