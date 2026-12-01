import AppKit

// 纯展示组件：会话选择、设置与操作由调用方持有。
final class ChatReadOnlyModelField: ModelSummaryButton {
    init() {
        super.init(frame:.zero)
        isBordered = false
        alignment = .left
        image = NSImage(systemSymbolName:"lock",accessibilityDescription:L10n.text(.conversation,"composerControls.accessibilityDescription")); imagePosition = .imageTrailing
        setAccessibilityRole(.staticText)
    }
    required init?(coder:NSCoder) {fatalError()}
    override var acceptsFirstResponder:Bool {false}
    override func mouseDown(with event:NSEvent) {nextResponder?.mouseDown(with:event)}
    func update(settings:DesktopReply.Settings?,conversation:Conversation?,notice:DesktopConversationSession.ModelNotice?,hookModel:String? = nil) {
        if let settings {
            let effort = settings.effort.map(ChatModelSettings.effortName) ?? L10n.text(.conversation,"composerControls.effort")
            let provider = settings.modelProvider ?? conversation?.modelProvider
            let identity = provider.map {APIProviderDirectory.identity(id:$0)}
            let providerIcon = provider == "openai" ? nil : AppIcons.apiProvider(identity?.catalogID)
            let providerTitle = provider == nil ? L10n.text(.conversation,"composerControls.providerTitle") : ModelPresentation.provider(provider,name:identity?.name,
                usesChatGPTAccount:conversation?.createdWithChatGPT == true)
            let providerSummary = provider == nil ? L10n.text(.conversation,"composerControls.providerTitle") : ModelPresentation.provider(provider,name:identity?.summaryName,
                usesChatGPTAccount:conversation?.createdWithChatGPT == true)
            setSummary(ModelPresentation.summary(model:settings.model,effort:effort,provider:providerSummary)+L10n.text(.conversation,"composerControls.update.text"),
                speed:ChatSpeed(tier:settings.serviceTier) ?? .standard,providerIcon:providerIcon)
            let source = settings.effortFromHistory ? L10n.text(.conversation,"composerControls.source") : ""
            var help = L10n.text(.conversation,"composerControls.help")+source
            if let providerTitle {help += L10n.text(.conversation,"composerControls.update.text.2")+providerTitle}
            help += L10n.text(.conversation,"composerControls.update.text.3")+settings.model+L10n.text(.conversation,"composerControls.update.text.4")+effort
            if let tier = settings.serviceTier {help += L10n.text(.conversation,"composerControls.update.text.5")+CodexServiceTier.displayName(tier)}
            hoverHelp = help
        } else if let hookModel {
            setSummary(ModelPresentation.name(hookModel),speed:.standard)
            hoverHelp = hookModel
        } else {
            setSummary(notice?.message ?? L10n.text(.conversation,"composerControls.update.text.6"),speed:.standard)
            setHoverHelp(title) { [weak self] in self?.hasTruncatedTitle == true }
        }
        setAccessibilityLabel(L10n.text(.conversation,hookModel == nil ? "composerControls.update.text.7" : "composerControls.hookModel"))
        setAccessibilityHelp(hoverHelp)
    }
}

final class WorkspaceLinkButton: NSButton,LinkCursorControl {
    private static let middleTruncatingParagraph:NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        return paragraph.copy() as! NSParagraphStyle
    }()
    var emphasizesLink = true
    var usesMonochromeLink = false
    var onOpen:(URL) -> Void = {_ in}
    private var directory:URL?
    private var displayedPath:String?
    init() {
        super.init(frame:.zero)
        isBordered = false; alignment = .left; font = .systemFont(ofSize:13)
        focusRingType = .exterior; target = self; action = #selector(openDirectory)
        (cell as? NSButtonCell)?.lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        setAccessibilityLabel(L10n.text(.workspace,"composerControls.text"))
        NotificationCenter.default.addObserver(self,selector:#selector(accentChanged),name:AppAccent.didChange,object:nil)
        update(path:"")
    }
    required init?(coder:NSCoder) {fatalError()}
    @objc private func accentChanged() {needsDisplay = true}
    func update(path:String,displayName:String? = nil) {
        let color = path.isEmpty || !emphasizesLink ? NSColor.secondaryLabelColor : usesMonochromeLink ? .labelColor : AppAccent.foregroundColor
        let text = path.isEmpty ? L10n.text(.workspace,"composerControls.update.text") : displayName ?? (path as NSString).abbreviatingWithTildeInPath
        guard displayedPath != path || attributedTitle.string != text || attributedTitle.attribute(.foregroundColor,at:0,effectiveRange:nil) as? NSColor != color || attributedTitle.attribute(.font,at:0,effectiveRange:nil) as? NSFont != font else {return}
        displayedPath = path
        directory = path.isEmpty ? nil : URL(fileURLWithPath:path,isDirectory:true)
        isEnabled = directory != nil
        var attributes:[NSAttributedString.Key:Any] = [.font:font!, .paragraphStyle:Self.middleTruncatingParagraph]
        if isEnabled && emphasizesLink {attributes.merge(LinkAppearance.attributes) {_,link in link}}
        attributes[.foregroundColor] = color
        attributedTitle = NSAttributedString(string:text,attributes:attributes)
        setHoverHelp(path.isEmpty ? nil : displayName ?? path) { [weak self] in self?.hasTruncatedTitle == true }
        setAccessibilityValue(path)
    }
    @objc private func openDirectory() {if let directory {onOpen(directory)}}
    override func resetCursorRects() {super.resetCursorRects(); if isEnabled {LinkAppearance.addCursorRect(bounds,to:self)}}
}
