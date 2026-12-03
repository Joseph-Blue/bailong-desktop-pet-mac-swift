import SwiftUI

extension NSAttributedString.Key {
    static let transcriptActions = NSAttributedString.Key("BailongTranscriptActions")
}

// 只属于显示层；按钮、完成时间和用量共用一条可换行的原生底栏。
final class TranscriptActions:NSObject {
    let result: TurnCompletion
    let text:String, threadID:String?, side:CGFloat, font:NSFont, showsActions:Bool
    var id:String {result.id}
    init(_ completion:TurnCompletion, font:NSFont, text:String = "", threadID:String? = nil, showsActions:Bool = true) {
        result = completion
        self.text = text
        self.threadID = threadID
        self.font = .systemFont(ofSize:max(11,font.pointSize-1))
        side = max(28,font.pointSize+12)
        self.showsActions = showsActions
    }
    var ended:String? {["completed":L10n.text(.conversation,"transcriptPresentation.text"),"failed":L10n.text(.tasks,"overview.state.3"),"interrupted":L10n.text(.conversation,"transcriptPresentation.text.3"),"cancelled":L10n.text(.conversation,"transcriptPresentation.text.4"),"canceled":L10n.text(.conversation,"transcriptPresentation.text.4")][result.status]}
    var completion:String {
        guard let ended else {return ""}
        let time = result.completedAt.map {$0.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM:.omitted)).minute(.twoDigits).second(.twoDigits))} ?? L10n.text(.conversation,"transcriptPresentation.text.5")
        return ended+" · "+time
    }
    override func isEqual(_ object:Any?) -> Bool {
        guard let other = object as? TranscriptActions else {return false}
        return result == other.result && text == other.text && threadID == other.threadID &&
            font == other.font && showsActions == other.showsActions
    }
    override var hash:Int {id.hashValue}
    func placeholder() -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = side; paragraph.maximumLineHeight = side; paragraph.paragraphSpacing = 12
        // 末尾不附加换行，否则 TextKit 的额外空行会再次继承整个底栏高度。
        return NSAttributedString(string:"\u{200B}",attributes:[.font:font,.paragraphStyle:paragraph,.transcriptActions:self])
    }
}

/// TextKit asks the SwiftUI footer for its height before reserving its paragraph.
final class TranscriptActionBar: NSView {
    private(set) var content: TranscriptActions
    private(set) var expanded = false
    private var countFormat: TokenCountFormat = .full
    var onToggle: (() -> Void)?
    private let host = NSHostingController(rootView: AnyView(EmptyView()))
    private var measurement: (width: CGFloat, height: CGFloat)?
    init(_ content: TranscriptActions) {
        self.content = content
        super.init(frame: .zero)
        host.view.autoresizingMask = [.width, .height]
        host.view.frame = bounds
        addSubview(host.view)
        onToggle = { [weak self] in
            guard let self else {return}
            PetPreferences.shared.set(!self.expanded,for:PetPreferences.tokenDetailsKey,from:self)
        }
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ content:TranscriptActions,expanded:Bool,format:TokenCountFormat) {
        guard self.content !== content || self.expanded != expanded || countFormat != format else {return}
        self.content = content; self.expanded = expanded; countFormat = format
        update()
    }
    private func update() {
        measurement = nil
        host.rootView = AnyView(TranscriptFooter(content: content, expanded: expanded, format: countFormat,
            toggle: { [weak self] in self?.onToggle?() }).id(content.id).modifier(PetTheme()))
    }
    func arrange(width: CGFloat) -> CGFloat {
        if let measurement, measurement.width == width { return measurement.height }
        let height = ceil(host.sizeThatFits(in: CGSize(width: max(1,width),height: 10000)).height)
        measurement = (width,height)
        return height
    }
}

private struct TranscriptFooter: View {
    @Environment(\.petAccentForeground) private var accentInk
    let content: TranscriptActions
    let expanded: Bool
    let format: TokenCountFormat
    let toggle: () -> Void
    private var font: NSFont { .monospacedDigitSystemFont(ofSize:content.font.pointSize,weight:.regular) }
    private var canExpand: Bool { content.result.usage != nil || content.result.usageError != nil }

    @ViewBuilder private var status: some View {
        if let ended = content.ended {
            let suffix = String(content.completion.dropFirst(ended.count))
            (Text(ended).foregroundColor(accentInk) + Text(suffix).foregroundColor(.secondary))
                .font(Font(content.font)).textSelection(.enabled)
        }
    }
    @ViewBuilder private var tokens: some View {
        if content.ended != nil {
            let amount = content.result.usage.map { TokenUsage.amount($0.total,separator:" ",format:format) }
            let value = amount ?? L10n.text(.conversation,content.result.usageError == nil ? "transcriptPresentation.configure.text" : "transcriptPresentation.configure.text.2")
            let title = L10n.text(.conversation,"transcriptPresentation.heading") + value
            if canExpand {
                InlineDisclosure(title:title,font:font,expanded:expanded,
                    accessibilityTitle:L10n.text(.conversation,"transcriptPresentation.configure.text.3"),toggle:toggle)
            } else { Text(title).font(Font(font)) }
        }
    }
    @ViewBuilder private var actions: some View {
        if content.showsActions {
            let copy = L10n.text(.diagnostics,"diagnostics.accessibilityDescription")
            HStack(spacing:8) {
                ReportCopyButton(title:copy,value:{ content.text },didCopy:{ _ in })
                    .labelStyle(.iconOnly).disabled(content.text.isEmpty).help(copy)
                    .frame(width:content.side,height:content.side)
                let open = L10n.text(.tasks,"bubble.button.7")
                Button { CodexConnection.openConversation(content.threadID) } label: {
                    Group {
                        if let icon = AppIcons.openAI { Image(nsImage:icon).resizable().scaledToFit() }
                        else { Image(systemName:"arrow.up.forward") }
                    }.frame(width:font.pointSize,height:font.pointSize)
                }.accessibilityLabel(open).help(open).frame(width:content.side,height:content.side)
            }.buttonStyle(.borderless)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) { status.fixedSize(); tokens.fixedSize(); Spacer(minLength:0); actions }
                VStack(alignment:.leading,spacing:4) {
                    HStack(spacing:12) { status.fixedSize(); tokens.fixedSize() }
                    if content.showsActions { actions.frame(maxWidth:.infinity,alignment:.trailing) }
                }
                VStack(alignment:.leading,spacing:4) {
                    status
                    tokens
                    if content.showsActions { actions.frame(maxWidth:.infinity,alignment:.trailing) }
                }
            }
            if expanded && canExpand {
                let detail = content.result.usage.map { TokenUsageDetailText.render($0,format:format,font:font,color:.secondaryLabelColor).text }
                    ?? NSAttributedString(string:content.result.usageError ?? "",attributes:[.font:font,.foregroundColor:NSColor.secondaryLabelColor])
                SelectableTextBlock(value:detail).padding(.bottom,max(4,font.pointSize/2))
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

enum TranscriptIcon {
    static func render(_ source:NSImage?,font:NSFont,description:String) -> NSAttributedString {
        guard let source else {return NSAttributedString()}
        let side = font.pointSize
        let image = NSImage(size:NSSize(width:side,height:side),flipped:false) {rect in
            source.draw(in:rect)
            AppAccent.foregroundColor.setFill(); rect.fill(using:.sourceIn)
            return true
        }
        image.cacheMode = .never; image.accessibilityDescription = description
        let attachment = NSTextAttachment(); attachment.image = image
        attachment.bounds = NSRect(x:0,y:(font.capHeight-side)/2,width:side,height:side)
        let result = NSMutableAttributedString(attributedString:NSAttributedString(attachment:attachment))
        result.append(NSAttributedString(string:" ",attributes:[.font:font]))
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 4; paragraph.paragraphSpacing = 6
        result.addAttributes([.font:font,.foregroundColor:AppAccent.foregroundColor,.paragraphStyle:paragraph],range:NSRange(location:0,length:result.length))
        return result
    }
}
