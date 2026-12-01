import AppKit
import ObjectiveC

// 给现有原生按钮附加拷贝行为，保留调用方的布局、内容来源和按钮样式。
final class CopyFeedback:NSObject {
    private static var association:UInt8 = 0
    private weak var button:NSButton?
    private let didCopy:((String) -> Void)?
    private let value:() -> String?
    private let originalTitle:String, originalHelp:String?
    private let originalImage:NSImage?, originalTint:NSColor?
    private let originalPosition:NSControl.ImagePosition
    private var timer:Timer?

    static func attach(to button:NSButton,didCopy:((String) -> Void)? = nil,value:@escaping () -> String?) {
        let feedback = CopyFeedback(button:button,didCopy:didCopy,value:value)
        objc_setAssociatedObject(button,&association,feedback,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        button.target = feedback; button.action = #selector(copyValue)
    }
    private init(button:NSButton,didCopy:((String) -> Void)?,value:@escaping () -> String?) {
        self.button = button; self.value = value; self.didCopy = didCopy
        originalTitle = button.imagePosition == .imageOnly ? "" : button.title; originalHelp = button.hoverHelp
        originalImage = button.image; originalTint = button.contentTintColor; originalPosition = button.imagePosition
        super.init()
        if button.imagePosition != .imageOnly {
            button.widthAnchor.constraint(greaterThanOrEqualToConstant:button.intrinsicContentSize.width).isActive = true
        }
    }
    @objc private func copyValue() {
        guard let button else {return}
        timer?.invalidate()
        let success:Bool
        let text = value()
        if let text {
            NSPasteboard.general.clearContents()
            success = NSPasteboard.general.setString(text,forType:.string)
        } else {success = false}
        let status = success ? L10n.text(.app,"copyFeedback.copyValue.text") : L10n.text(.app,"copyFeedback.copyValue.text.2")
        if originalPosition != .imageOnly {button.title = status}
        if originalImage != nil {
            button.image = NSImage(systemSymbolName:success ? "checkmark" : "exclamationmark.triangle",accessibilityDescription:status)
            button.contentTintColor = success ? StatusTextColor.green : StatusTextColor.orange
        }
        button.imagePosition = originalPosition
        button.hoverHelp = success ? (originalPosition == .imageOnly ? status : nil) : L10n.text(.app,"copyFeedback.copyValue.text.3")
        button.setAccessibilityLabel(status)
        button.needsDisplay = true
        let timer = Timer(timeInterval:1.5,repeats:false) { [weak self] _ in self?.restore() }
        self.timer = timer; RunLoop.main.add(timer,forMode:.common)
        if success,let text {didCopy?(text)}
    }
    private func restore() {
        guard let button else {return}
        button.title = originalTitle; button.image = originalImage; button.imagePosition = originalPosition; button.contentTintColor = originalTint
        button.hoverHelp = originalHelp
        button.setAccessibilityLabel(originalTitle.isEmpty ? (originalHelp ?? L10n.text(.app,"copyFeedback.restore.text")) : originalTitle)
        button.needsDisplay = true; timer = nil
    }
    deinit {timer?.invalidate()}
}
