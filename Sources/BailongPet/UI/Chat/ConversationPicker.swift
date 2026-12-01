import SwiftUI

final class ConversationPicker:NSButton {
    var conversations:() -> [Conversation] = {[]}
    var onSelect:(String) -> Void = {_ in}
    private var panel:ConversationSearchPanel?
    var isPresented:Bool {panel != nil}

    init() {
        super.init(frame:.zero)
        title = L10n.text(.conversation,"conversationPicker.title"); bezelStyle = .rounded
        image = NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil); imagePosition = .imageTrailing
        target = self; action = #selector(open)
        setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        (cell as? NSButtonCell)?.lineBreakMode = .byTruncatingMiddle
        setAccessibilityLabel(L10n.text(.conversation,"conversationPicker.text"))
    }
    required init?(coder:NSCoder) {fatalError()}

    func close(restoreFocus:Bool = true) {
        guard let panel else {return}
        self.panel = nil
        let parent = panel.parent, returnKey = restoreFocus && panel.isKeyWindow
        NotificationCenter.default.removeObserver(self,name:NSWindow.didMoveNotification,object:parent)
        NotificationCenter.default.removeObserver(self,name:NSWindow.didResizeNotification,object:parent)
        NotificationCenter.default.removeObserver(self,name:NSWindow.didBecomeKeyNotification,object:nil)
        NotificationCenter.default.removeObserver(self,name:NSApplication.didResignActiveNotification,object:NSApp)
        parent?.removeChildWindow(panel)
        panel.ignoresMouseEvents = true
        if returnKey,let parent,parent.isVisible {parent.makeKey()}
        panel.dismiss()
    }
    func containsInteraction(at point:NSPoint,window:NSWindow?) -> Bool {
        guard let panel else {return false}
        return panel === window || panel.frame.contains(point)
    }
    func dismissIfOutside(at point:NSPoint,window target:NSWindow?) {
        guard isPresented,!containsInteraction(at:point,window:target),
              window?.convertToScreen(convert(bounds,to:nil)).contains(point) != true else {return}
        close(restoreFocus:false)
    }
    @objc private func otherWindowBecameKey(_ notification:Notification) {
        guard let next = notification.object as? NSWindow,next !== panel,next !== window else {return}
        dismissForDeactivation()
    }
    @objc private func dismissForDeactivation() {close(restoreFocus:false)}
    @objc private func open() {
        if isPresented {close(); return}
        guard let parent = window else {return}
        let content = ConversationPickerContent(conversations:conversations())
        content.onSelect = { [weak self] key in self?.close(); self?.onSelect(key) }
        let panel = ConversationSearchPanel(content:content)
        self.panel = panel
        panel.level = parent.level
        panel.onCancel = { [weak self] in self?.close() }
        positionPanel()
        parent.addChildWindow(panel,ordered:.above)
        panel.present()
        panel.makeFirstResponder(content.search)
        for name in [NSWindow.didMoveNotification,NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(positionPanel),name:name,object:parent)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(otherWindowBecameKey(_:)),name:NSWindow.didBecomeKeyNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(dismissForDeactivation),name:NSApplication.didResignActiveNotification,object:NSApp)
    }
    @objc private func positionPanel() {
        guard let panel,let parent = window,let screen = PanelPresentation.screen(for:parent) else {return}
        let anchor = parent.convertToScreen(convert(bounds,to:nil))
        panel.position(at:anchor,on:screen.visibleFrame)
    }
}

private final class ConversationSearchPanel:ContentCursorPanel {
    var onCancel:() -> Void = {}
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
    override func cancelOperation(_ sender:Any?) {onCancel()}
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            if !content.clearSearch() { onCancel() }
            return true
        }
        return super.performKeyEquivalent(with:event)
    }

    private let material = NSVisualEffectView()
    private let content:ConversationPickerContent
    private let arrow:CGFloat = 10
    private var above = true
    private var tipX:CGFloat = 0
    init(content:ConversationPickerContent) {
        self.content = content
        super.init(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let root = NSView()
        contentView = root
        root.addSubview(material); material.addSubview(content.view)
        material.material = .popover; material.blendingMode = .behindWindow; material.state = .active
        content.view.wantsLayer = true
        content.view.layer?.cornerRadius = 14
        content.view.layer?.masksToBounds = true
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        isReleasedWhenClosed = false; hidesOnDeactivate = false; animationBehavior = .none
        setAccessibilityRole(.popover)
        setAccessibilityLabel(L10n.text(.conversation,"conversationPicker.text.2"))
    }

    func present() {
        PanelPresentation.setAnchoredWindowLevel(self)
        alphaValue = DisclosureMotion.enabled ? 0 : 1
        makeKeyAndOrderFront(nil)
        if alphaValue == 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                animator().alphaValue = 1
            }
        }
    }

    func dismiss() {
        guard DisclosureMotion.enabled else {orderOut(nil); return}
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 0
        } completionHandler: {
            self.orderOut(nil)
        }
    }

    func position(at anchor:NSRect,on screen:NSRect) {
        let area = screen.insetBy(dx:4,dy:4)
        let top = area.maxY-anchor.maxY, bottom = anchor.minY-area.minY
        let opensAbove = top >= 320+arrow || top >= bottom
        let size = NSSize(width:min(400,area.width),height:min(320+arrow,max(arrow+1,opensAbove ? top : bottom)))
        let x = max(area.minX,min(anchor.midX-size.width/2,area.maxX-size.width))
        let y = opensAbove ? anchor.maxY : anchor.minY-size.height
        let frame = NSRect(origin:NSPoint(x:x,y:y),size:size)
        let tip = max(24,min(size.width-24,anchor.midX-x))
        let changed = material.frame.size != size || above != opensAbove || tipX != tip
        if self.frame != frame {setFrame(frame,display:false)}
        guard changed else {return}
        above = opensAbove; tipX = tip
        let bounds = NSRect(origin:.zero,size:size)
        material.frame = bounds
        let body = NSRect(x:0,y:above ? arrow : 0,width:size.width,height:size.height-arrow)
        content.view.frame = body
        material.maskImage = NSImage(size:size,flipped:false) { [arrow] _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect:body,xRadius:14,yRadius:14).fill()
            let base = opensAbove ? body.minY+1 : body.maxY-1
            let pointer = NSBezierPath()
            pointer.move(to:NSPoint(x:tip-arrow,y:base))
            pointer.line(to:NSPoint(x:tip,y:opensAbove ? bounds.minY : bounds.maxY))
            pointer.line(to:NSPoint(x:tip+arrow,y:base))
            pointer.close(); pointer.fill()
            return true
        }
        invalidateShadow()
    }
}

private final class ConversationPickerState: ObservableObject {
    @Published var query = ""
}

private struct PickerSearch: NSViewRepresentable {
    let field: NSSearchField

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.focusRingType = .none
        container.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            field.topAnchor.constraint(equalTo: container.topAnchor),
            field.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        TextInputFocusRing(surface: field, input: field, in: container)
        return container
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct ConversationPickerView: View {
    let rows: [ConversationListRow]
    let search: NSSearchField
    @ObservedObject var state: ConversationPickerState
    let select: (String) -> Void

    var body: some View {
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? rows : rows.filter {
            ($0.title + " " + ($0.snippet ?? "")).localizedStandardContains(query)
        }
        VStack(spacing: 8) {
            PickerSearch(field: search).frame(height: 24).padding(.horizontal, 12).padding(.top, 12)
            if filtered.isEmpty {
                Text(L10n.text(.conversation, "conversationPicker.table")).foregroundStyle(.secondary).padding(.top, 12)
                Spacer()
            } else {
                List(selection: Binding<String?>(get: { nil }, set: { if let key = $0 { select(key) } })) {
                    ForEach(filtered) { row in
                        ConversationRowLabel(row: row, query: query).tag(row.id)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.modifier(PetAccentTint())
    }
}

private final class ConversationPickerContent: NSViewController, NSSearchFieldDelegate {
    let search = NSSearchField()
    private let state = ConversationPickerState()
    private let rows: [ConversationListRow]
    var onSelect: (String) -> Void = { _ in }

    init(conversations: [Conversation]) {
        rows = conversations.map { conversation in
            let active = conversation.turns.last.map { activeStatuses.contains($0.status) } ?? false
            let status = active ? L10n.text(.conversation, "conversationPicker.tableView.text") : ""
            return ConversationListRow(conversation, snippet: status + conversation.cwd)
        }
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        search.placeholderString = L10n.text(.conversation, "conversationPicker.loadView.text")
        search.sendsSearchStringImmediately = true
        search.delegate = self
        let host = NSHostingView(rootView: ConversationPickerView(rows: rows, search: search, state: state,
                                                                   select: { [weak self] in self?.onSelect($0) }))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 320)
        view = host
    }
    func controlTextDidChange(_ note: Notification) {
        if (search.currentEditor() as? NSTextView)?.hasMarkedText() != true { state.query = search.stringValue }
    }
    func clearSearch() -> Bool {
        guard !search.stringValue.isEmpty else { return false }
        search.stringValue = ""
        state.query = ""
        return true
    }
}
