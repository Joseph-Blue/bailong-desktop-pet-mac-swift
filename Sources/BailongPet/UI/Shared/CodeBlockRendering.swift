import SwiftUI

extension NSAttributedString.Key {
    static let codeBlockHeader = NSAttributedString.Key("BailongCodeBlockHeader")
}

final class CodeBlockContent:NSObject {
    let code:String, language:String
    let font:NSFont
    var headerHeight:CGFloat {CodeBlockHeaderLayout.height(for:font)}
    init(code:String,language:String,font:NSFont) {self.code = code; self.language = language; self.font = font}
    var label:String {
        ["swift":"Swift","python":"Python","py":"Python","js":"JavaScript","javascript":"JavaScript","ts":"TypeScript","typescript":"TypeScript","json":"JSON","html":"HTML","css":"CSS","sql":"SQL" ][language.lowercased()] ?? (language.isEmpty ? L10n.text(.conversation,"codeBlockRendering.text") : language)
    }
    override func isEqual(_ object:Any?) -> Bool {
        guard let other = object as? CodeBlockContent else {return false}
        return code == other.code && language == other.language && font == other.font
    }
    override var hash:Int {code.hashValue ^ language.hashValue ^ font.hash}
}

// 单个原生文本表格单元承载语言栏与正文，绘制统一圆角边界。
private final class RoundedCodeBlock:NSTextTableBlock {
    override func drawBackground(withFrame frameRect:NSRect,in controlView:NSView?,characterRange:NSRange,layoutManager:NSLayoutManager) {
        let rect = frameRect.insetBy(dx:0.5,dy:0.5)
        let path = NSBezierPath(roundedRect:rect,xRadius:8,yRadius:8)
        NSColor.controlBackgroundColor.setFill(); path.fill()
        NSColor.separatorColor.setStroke(); path.lineWidth = 0.5; path.stroke()
    }
}

enum CodeBlockHeaderLayout {
    static let padding:CGFloat = 10
    static let gap:CGFloat = 6
    static func height(for font:NSFont) -> CGFloat {max(24,ceil(font.ascender-font.descender)+4)}
}

enum CodeBlockRendering {
    static func highlighted(_ code:String,language:String,font:NSFont) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string:code,attributes:[.font:font,.foregroundColor:NSColor.labelColor])
        let language = language.lowercased()
        let supported:Set<String> = ["swift","python","py","javascript","js","typescript","ts","jsx","tsx","json","bash","sh","zsh","shell","c","cpp","c++","csharp","cs","java","go","rust","rs","sql","yaml","yml"]
        guard supported.contains(language) else {return result}
        // 单次词法扫描，注释与字符串内部不再次染色；不改变原文、缩进和搜索索引。
        let pattern = #"(?s:/\*.*?(?:\*/|\z))|(?m://[^\n]*|#[^\n]*)|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\b[0-9]+(?:\.[0-9]+)?\b|\b[A-Za-z_][A-Za-z_0-9]*\b"#
        let regex = try! NSRegularExpression(pattern:pattern)
        let keywords:Set<String> = Set("let var func function class struct enum protocol extension import from return if else guard switch case default break continue for while in do try catch throw throws async await public private static final override init nil null true false def lambda pass with as elif except finally raise yield const export new interface type package fn impl pub use mut match self super select where insert into update delete join and or not is end then fi done local".split(separator:" ").map(String.init))
        let ns = code as NSString
        let hashComments = ["python","py","bash","sh","zsh","shell","yaml","yml"].contains(language)
        for match in regex.matches(in:code,range:NSRange(location:0,length:ns.length)) {
            let token = ns.substring(with:match.range), color:NSColor?
            if token.hasPrefix("//") || token.hasPrefix("/*") || (hashComments && token.hasPrefix("#")) {color = .secondaryLabelColor}
            else if token.hasPrefix("\"") || token.hasPrefix("'") || token.hasPrefix("`") {color = StatusTextColor.green}
            else if keywords.contains(token.lowercased()) {color = StatusTextColor.pink}
            else if token.first?.isNumber == true {color = StatusTextColor.orange}
            else if NSMaxRange(match.range) < ns.length,ns.substring(from:NSMaxRange(match.range)).drop(while:{$0 == " "}).first == "(" {color = StatusTextColor.purple}
            else {color = nil}
            if let color {result.addAttribute(.foregroundColor,value:color,range:match.range)}
        }
        return result
    }
    static func render(_ code:String,language:String,font:NSFont) -> NSAttributedString {
        let mono = NSFont.monospacedSystemFont(ofSize:max(10,font.pointSize-1),weight:.regular)
        let headerFont = NSFont.systemFont(ofSize:font.pointSize,weight:.medium)
        let data = CodeBlockContent(code:code,language:language,font:headerFont)
        let table = NSTextTable(); table.numberOfColumns = 1; table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.setContentWidth(100,type:.percentageValueType); table.collapsesBorders = true
        let cell = RoundedCodeBlock(table:table,startingRow:0,rowSpan:1,startingColumn:0,columnSpan:1)
        cell.setContentWidth(100,type:.percentageValueType); cell.setWidth(CodeBlockHeaderLayout.padding,type:.absoluteValueType,for:.padding)
        cell.setWidth(6,type:.absoluteValueType,for:.padding,edge:.minY)
        func paragraph(_ row:Int) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle(); style.textBlocks = [cell]; style.paragraphSpacing = 0; style.lineSpacing = 2
            style.defaultTabInterval = ("    " as NSString).size(withAttributes:[.font:mono]).width
            style.lineBreakMode = .byCharWrapping
            if row == 0 {style.tailIndent = -(data.headerHeight+CodeBlockHeaderLayout.gap); style.minimumLineHeight = data.headerHeight; style.paragraphSpacing = CodeBlockHeaderLayout.gap}
            return style
        }
        let result = NSMutableAttributedString(string:data.label+"\n",attributes:[.font:headerFont,.foregroundColor:NSColor.secondaryLabelColor,.paragraphStyle:paragraph(0),.codeBlockHeader:data])
        let body = highlighted(code,language:language,font:mono)
        if !code.hasSuffix("\n") {body.append(NSAttributedString(string:"\n",attributes:[.font:mono]))}
        body.addAttribute(.paragraphStyle,value:paragraph(1),range:NSRange(location:0,length:body.length))
        result.append(body); return result
    }
}

/// TextKit positions this SwiftUI control in the header line of the text table.
final class CodeBlockToolbar: NSHostingView<AnyView> {
    var content: CodeBlockContent {
        didSet { if !oldValue.isEqual(content) { rootView = Self.button(content) } }
    }
    init(_ content: CodeBlockContent) {
        self.content = content
        super.init(rootView: Self.button(content))
        sizingOptions = []
    }
    required init(rootView: AnyView) { fatalError() }
    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ content: CodeBlockContent) -> AnyView {
        let label = L10n.text(.conversation, "codeBlockRendering.label")
        return AnyView(ReportCopyButton(title: label, value: { content.code }, didCopy: { _ in })
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(label).modifier(PetAccentTint()))
    }
}
