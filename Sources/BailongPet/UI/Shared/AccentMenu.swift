import SwiftUI

// 菜单生命周期、快捷键和子菜单由 NSMenu 管理，只有手动选色时才提供行视图。
final class AccentMenuRows: NSObject, NSMenuDelegate {
    static let shared = AccentMenuRows()

    static func menu(title:String = "") -> NSMenu {
        let menu = NSMenu(title:title)
        menu.delegate = shared
        return menu
    }

    func menuNeedsUpdate(_ menu:NSMenu) {
        prepare(menu)
    }
    func prepare(_ menu:NSMenu,picker:NSPopUpButton? = nil) {
        let custom = AppAccent.selection != "system"
        let hasImages = menu.items.contains {$0.image != nil}
        for item in menu.items where !item.isSeparatorItem {
            if TextContextMenu.isSystemInputItem(item) {continue}
            if let row = item.view as? AccentMenuRow {
                if custom {row.picker = picker; row.update(item, highlighted:item.isHighlighted)} else {item.view = nil}
            } else if custom && item.view == nil {
                item.view = AccentMenuRow(item:item,font:menu.font ?? .menuFont(ofSize:0),hasImages:hasImages,picker:picker)
            }
        }
    }

    func menu(_ menu:NSMenu,willHighlight item:NSMenuItem?) {
        for option in menu.items {
            (option.view as? AccentMenuRow)?.update(option, highlighted:option === item)
        }
    }
}

class AccentPopUpButton:NSPopUpButton,NSMenuDelegate {
    override init(frame:NSRect = .zero,pullsDown:Bool = false) {
        super.init(frame:frame,pullsDown:pullsDown)
        menu?.delegate = self
    }
    required init?(coder:NSCoder) {fatalError()}
    func menuNeedsUpdate(_ menu:NSMenu) {AccentMenuRows.shared.prepare(menu,picker:self)}
    func menu(_ menu:NSMenu,willHighlight item:NSMenuItem?) {AccentMenuRows.shared.menu(menu,willHighlight:item)}
}

private final class AccentMenuRow: NSView {
    private static let iconSide:CGFloat = 15
    private let host = NSHostingView(rootView:AnyView(EmptyView()))
    private let hasImages:Bool
    weak var picker:NSPopUpButton?

    init(item:NSMenuItem,font:NSFont,hasImages:Bool,picker:NSPopUpButton?) {
        self.hasImages = hasImages; self.picker = picker
        let titleWidth = Self.title(for:item,font:font).size().width
        let shortcut = Self.shortcut(for:item)
        let trailing = shortcut.isEmpty ? 20 : (shortcut as NSString).size(withAttributes:[.font:font]).width + 22
        let width = ceil(24 + (hasImages ? Self.iconSide + 7 : 0) + titleWidth + trailing)
        super.init(frame:NSRect(x:0,y:0,width:width,height:ceil(font.ascender-font.descender)+7))
        autoresizingMask = [.width]
        mount()
        update(item,highlighted:false)
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) {
        hasImages = coder.decodeBool(forKey:"hasImages")
        super.init(coder:coder)
        for view in subviews { view.removeFromSuperview() }
        mount()
    }
    override func encode(with coder:NSCoder) {
        super.encode(with:coder)
        coder.encode(hasImages,forKey:"hasImages")
    }

    private static func title(for item:NSMenuItem,font:NSFont) -> NSAttributedString {
        if let title = item.attributedTitle,title.length > 0 {return title}
        return NSAttributedString(string:item.title,attributes:[.font:font])
    }
    private static func shortcut(for item:NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else {return ""}
        let modifiers = item.keyEquivalentModifierMask
        var value = ""
        for (flag,symbol) in [(NSEvent.ModifierFlags.control,"⌃"),(.option,"⌥"),(.shift,"⇧"),(.command,"⌘")] where modifiers.contains(flag) {
            value += symbol
        }
        return value + item.keyEquivalent.uppercased()
    }

    private func mount() {
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width,.height]
        addSubview(host)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let item = enclosingMenuItem { update(item,highlighted:item.isHighlighted) }
    }
    func update(_ item:NSMenuItem,highlighted:Bool) {
        let font = item.menu?.font ?? .menuFont(ofSize:0)
        let attributed = Self.title(for:item,font:font)
        let columns = attributed.string.components(separatedBy:"\t")
        let tabs = attributed.length > 0 ? (attributed.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle)?.tabStops : nil
        let selected = highlighted && item.isEnabled
        let ink: NSColor = selected ? AppAccent.textOnFill : item.isEnabled ? .labelColor : .disabledControlTextColor
        let body = HStack(spacing:0) {
            Group {
                if item.state == .off { Color.clear }
                else { Image(systemName:item.state == .mixed ? "minus" : "checkmark").font(.system(size:10,weight:.semibold)) }
            }.frame(width:21)
            if hasImages {
                Group {
                    if let image = item.image {
                        Image(nsImage:image).renderingMode(image.isTemplate ? .template : .original).resizable().scaledToFit()
                    } else { Color.clear }
                }.frame(width:Self.iconSide,height:Self.iconSide).padding(.trailing,7)
            }
            if columns.count == 2,let tab = tabs?.first {
                Text(verbatim:columns[0]).frame(width:tab.location,alignment:.leading)
                Text(verbatim:columns[1])
            } else { Text(verbatim:attributed.string) }
            Spacer(minLength:8)
            if item.submenu != nil { Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)) }
            else { Text(verbatim:Self.shortcut(for:item)) }
        }.font(Font(font)).foregroundStyle(Color(nsColor:ink)).lineLimit(1)
            .padding(.trailing,7).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(selected ? Color(nsColor:AppAccent.color) : .clear,in:RoundedRectangle(cornerRadius:5))
            .padding(.horizontal,2)
        host.rootView = AnyView(body)
    }
    override func hitTest(_ point:NSPoint) -> NSView? {
        enclosingMenuItem?.submenu == nil && bounds.contains(point) ? self : nil
    }
    override func mouseUp(with event:NSEvent) {
        guard bounds.contains(convert(event.locationInWindow,from:nil)),let item = enclosingMenuItem,
              item.isEnabled,let menu = item.menu else {return}
        let index = menu.index(of:item)
        menu.cancelTracking()
        if let picker {
            picker.select(item)
            picker.sendAction(picker.action,to:picker.target)
        } else {menu.performActionForItem(at:index)}
    }
}
