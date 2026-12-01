import AppKit

// 仅“称呼与个性”页使用；高亮是显示属性，偏好和剪贴板始终保留纯文本。
enum SettingsTemplateTokens {
    struct Item {
        let setting:String, name:String, token:String, keyEquivalent:String
        let roleColor: NSColor?
        var color: NSColor {
            let accent = AppAccent.color
            return NSColor(name: nil) { appearance in
                let owner = AppAccent.foregroundColor(accent, for: appearance)
                guard let roleColor else { return owner }
                var ink = roleColor
                appearance.performAsCurrentDrawingAppearance {
                    if let a = owner.usingColorSpace(.sRGB), let b = roleColor.usingColorSpace(.sRGB) {
                        let distance = abs(a.hueComponent - b.hueComponent)
                        if a.saturationComponent > 0.2 && min(distance, 1-distance) < 0.07 {
                            ink = AppAccent.foregroundColor(.systemTeal, for: appearance)
                        }
                    }
                }
                return ink
            }
        }
        let image:() -> NSImage?
        var title:String {L10n.text(.settings,"settingsControls.item.text")+name+"："}
    }
    private static func ink(_ light:(CGFloat,CGFloat,CGFloat), _ dark:(CGFloat,CGFloat,CGFloat)) -> NSColor {
        NSColor(name:nil) {appearance in
            let rgb = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:rgb.0,green:rgb.1,blue:rgb.2,alpha:1)
        }
    }
    static let items: [Item] = [
        Item(setting:"ownerName",name:L10n.text(.settings,"settingsControls.ink.name"),token:TemplateSyntax.userName,keyEquivalent:"1",roleColor:nil,
             image:{NSImage(systemSymbolName:"person.crop.circle",accessibilityDescription:nil)}),
        Item(setting:"petName",name:L10n.text(.settings,"settingsControls.ink.name.2"),token:TemplateSyntax.petName,keyEquivalent:"2",roleColor:ink((0.62,0.27,0.02),(1,0.72,0.40)),
             image:{AppIcons.petAvatarTemplate}),
        Item(setting:"customAddress",name:L10n.text(.settings,"identity.names.5"),token:TemplateSyntax.customAddress,keyEquivalent:"3",roleColor:ink((0.12,0.34,0.68),(0.45,0.73,1)),
             image:{NSImage(systemSymbolName:"person.text.rectangle",accessibilityDescription:nil)})
    ]
    static func ranges(in text:String, apply:(NSRange,NSColor)->Void) {
        let value = text as NSString
        for item in items {
            var start = 0
            while start < value.length {
                let range = value.range(of:item.token,range:NSRange(location:start,length:value.length-start))
                guard range.location != NSNotFound else {break}
                apply(range,item.color); start = NSMaxRange(range)
            }
        }
    }
}
final class SettingsTemplateField: NSTextField {
    override class var cellClass:AnyClass? {
        get {SettingsTokenFieldCell.self}
        set {}
    }
    private(set) lazy var tokenEditor: SettingsTemplateEditor = {
        let storage = NSTextStorage()
        let manager = SettingsTokenLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let editor = SettingsTemplateEditor(frame: .zero, textContainer: container)
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.allowsUndo = true
        return editor
    }()
    var allowsTokens = true
    func refreshHighlight() {
        if let editor = currentEditor() as? SettingsTemplateEditor {editor.refreshHighlight(); return}
        let value = NSMutableAttributedString(string:stringValue,attributes:[.font:font ?? NSFont.systemFont(ofSize:13),.foregroundColor:NSColor.labelColor])
        if allowsTokens {SettingsTemplateTokens.ranges(in:stringValue) {range,color in
            value.addAttribute(.foregroundColor,value:color,range:range)
        }
        }
        attributedStringValue = value
    }
    override func viewDidChangeEffectiveAppearance() {super.viewDidChangeEffectiveAppearance(); needsDisplay = true}
}
final class SettingsTemplateEditor: AppTextView, TemplateContextMenu {
    var allowsTokens = true
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            // 点击聚焦尚未修改文字；等 AppKit 完成 field editor 的内容装载再高亮。
            DispatchQueue.main.async { [weak self] in
                guard let self,self.window?.firstResponder === self else {return}
                self.refreshHighlight()
            }
        }
        return accepted
    }
    override func menu(for event:NSEvent) -> NSMenu? {
        let menu = compactContextMenu(for:event)
        guard allowsTokens else {return menu}
        menu.addItem(.separator())
        let font = NSFont.menuFont(ofSize:0)
        let tab = SettingsTemplateTokens.items.map {($0.title as NSString).size(withAttributes:[.font:font]).width}.max()! + 20
        let paragraph = NSMutableParagraphStyle(); paragraph.tabStops = [NSTextTab(textAlignment:.left,location:tab)]
        for entry in SettingsTemplateTokens.items {
            let title = entry.title+"\t"+entry.token
            let item = NSMenuItem(title:title,action:#selector(insertTokenFromMenu(_:)),keyEquivalent:entry.keyEquivalent)
            item.keyEquivalentModifierMask = .command
            item.image = entry.image()
            item.attributedTitle = NSAttributedString(string:title,attributes:[.font:font,.paragraphStyle:paragraph])
            item.representedObject = entry.token; item.target = self; menu.addItem(item)
        }
        menu.showProvidedImages()
        return menu
    }
    @objc private func insertTokenFromMenu(_ sender:NSMenuItem) {
        guard let token = sender.representedObject as? String else {return}
        insertTemplateToken(token)
    }
    @discardableResult func insertTemplateToken(_ token:String) -> Bool {
        guard allowsTokens,isEditable,!hasMarkedText() else {return false}
        insertText(token,replacementRange:selectedRange())
        return true
    }
    override func deleteBackward(_ sender:Any?) {
        guard allowsTokens,!hasMarkedText() else {super.deleteBackward(sender); return}
        let selection = selectedRange()
        var deletion = selection
        var touchesToken = false
        SettingsTemplateTokens.ranges(in:string) {range,_ in
            let intersects = selection.length == 0
                ? selection.location > range.location && selection.location <= NSMaxRange(range)
                : NSIntersectionRange(selection,range).length > 0
            if intersects {
                deletion = NSUnionRange(deletion,range); touchesToken = true
            }
        }
        guard touchesToken else {super.deleteBackward(sender); return}
        // 使用原生编辑入口，沿用撤销、字数限制及偏好保存通知。
        insertText("",replacementRange:deletion)
    }
    override func paste(_ sender:Any?) {pasteAsPlainText(sender)}
    override func didChangeText() {super.didChangeText(); refreshHighlight()}
    func refreshHighlight() {
        guard !hasMarkedText(), let layoutManager = layoutManager as? SettingsTokenLayoutManager else {return}
        layoutManager.showsTokens = allowsTokens
        let whole = NSRange(location:0,length:(string as NSString).length)
        layoutManager.removeTemporaryAttribute(.foregroundColor,forCharacterRange:whole)
        layoutManager.removeTemporaryAttribute(.backgroundColor,forCharacterRange:whole)
        // 旧字段属性由 AppKit 带入编辑器时一并去掉，不再逐字绘制背景。
        textStorage?.removeAttribute(.backgroundColor,range:whole)
        needsDisplay = true
        guard allowsTokens else {return}
        SettingsTemplateTokens.ranges(in:string) {range,color in
            layoutManager.addTemporaryAttribute(.foregroundColor,value:color,forCharacterRange:range)
        }
    }
    override func viewDidChangeEffectiveAppearance() {super.viewDidChangeEffectiveAppearance(); needsDisplay = true}
}
