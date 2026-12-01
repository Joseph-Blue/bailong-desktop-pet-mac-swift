import AppKit

private final class MarkdownTable: NSTextTable {
    var rowCount = 0

    override func drawBackground(for block: NSTextTableBlock, withFrame frame: NSRect, in view: NSView,
                                 characterRange: NSRange, layoutManager: NSLayoutManager) {
        super.drawBackground(for: block, withFrame: frame, in: view, characterRange: characterRange, layoutManager: layoutManager)
        let first = block.startingColumn == 0, last = block.startingColumn + 1 == numberOfColumns
        let top = block.startingRow == 0, bottom = block.startingRow + 1 == rowCount
        guard first || last || top || bottom else { return }
        // TextKit 传入整行等高的格框。将内侧边延伸到裁剪区外，只在表格四角留下圆弧。
        let radius: CGFloat = 6
        let left = first ? frame.minX + 0.5 : frame.minX - radius - 1
        let right = last ? frame.maxX - 0.5 : frame.maxX + radius + 1
        let upper = top ? frame.minY + 0.5 : frame.minY - radius - 1
        let lower = bottom ? frame.maxY - 0.5 : frame.maxY + radius + 1
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: frame).addClip()
        let outline = NSBezierPath(roundedRect: NSRect(x: left, y: upper, width: right-left, height: lower-upper),
                                   xRadius: radius, yRadius: radius)
        NSColor.separatorColor.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }
}

// Foundation 负责 Markdown 解析，AppKit 负责文字显示；原始历史仍保存原文。
enum MarkdownText {
    static func renderUserInput(_ source:String,font:NSFont,linkColor:NSColor = AppAccent.foregroundColor) -> NSAttributedString {
        render(UserInputText.display(source),font:font,lineSpacing:2,paragraphSpacing:0,inlineOnly:true,linkColor:linkColor)
    }
    private struct TableContent {
        let columns: [PresentationIntent.TableColumn]
        var rows = [Int]()
        var headers = Set<Int>()
        var cells = [Int:[Int:NSMutableAttributedString]]()
    }
    private struct Fragment {
        let block: Int?
        let table: Int?
        var code: Int? = nil
        let text: NSAttributedString
    }
    static func render(_ source: String, font: NSFont = .systemFont(ofSize:14), color: NSColor = .labelColor,
                       lineSpacing: CGFloat = 4, paragraphSpacing: CGFloat = 12,inlineOnly:Bool = false,
                       linkColor:NSColor = AppAccent.foregroundColor, renderFormulas: Bool = true) -> NSAttributedString {
        // 生成中的 Markdown 可能尚未闭合，此时保留可解析内容或原文。
        let hasFileCitation = source.contains(CodexFileCitation.marker)
        let mayHaveMath = MarkdownFormula.hasDelimiter(source)
        func parse(_ text: String, positions: Bool) -> AttributedString {
            (try? AttributedString(markdown: text, options: .init(
                interpretedSyntax: inlineOnly ? .inlineOnlyPreservingWhitespace : .full,
                failurePolicy: .returnPartiallyParsedIfPossible, appliesSourcePositionAttributes: positions))) ?? AttributedString(text)
        }
        var parsed = parse(source, positions: hasFileCitation || mayHaveMath)
        var displaySource = source
        if hasFileCitation {
            displaySource = CodexFileCitation.markdown(source, parsed: parsed)
            if displaySource != source { parsed = parse(displaySource, positions: mayHaveMath) }
        }
        var formulas = [String:MarkdownFormula]()
        if mayHaveMath {
            let prepared = MarkdownFormula.prepare(displaySource, parsed: parsed)
            formulas = prepared.1
            if !formulas.isEmpty { parsed = parse(prepared.0, positions: false) }
        }
        var fragments = [Fragment](), tables = [Int:TableContent](), codeBlocks = [Int:(language:String,text:String)]()
        var previousItem: Int?
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.first?.identity
            var level: Int?, ordinal: Int?, itemID: Int?, tableRow: Int?, tableID: Int?, column: Int?, codeID:Int?
            var codeLanguage = ""
            var listDepth = 0, ordered = false, codeBlock = false, quote = false, header = false
            for component in components {
                switch component.kind {
                case .header(let value): level = value
                case .listItem(let value): if itemID == nil {ordinal = value; itemID = component.identity}
                case .orderedList: if listDepth == 0 {ordered = true}; listDepth += 1
                case .unorderedList: listDepth += 1
                case .codeBlock(let language): codeBlock = true; codeID = component.identity; codeLanguage = language ?? ""
                case .blockQuote: quote = true
                case .table(let columns):
                    tableID = component.identity
                    if tables[component.identity] == nil {tables[component.identity] = TableContent(columns:columns)}
                case .tableRow: tableRow = component.identity
                case .tableHeaderRow: tableRow = component.identity; header = true
                case .tableCell(let value): column = value
                default: break
                }
            }
            let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = lineSpacing; paragraph.paragraphSpacing = paragraphSpacing
            var prefix = ""
            if itemID != nil {
                paragraph.firstLineHeadIndent = CGFloat(max(0,listDepth-1))*20
                paragraph.headIndent = paragraph.firstLineHeadIndent+24
                paragraph.tabStops = [NSTextTab(textAlignment:.left,location:paragraph.headIndent)]
                if itemID != previousItem {prefix = ordered ? "\(ordinal ?? 1).\t" : "•\t"}
            } else if quote {paragraph.headIndent = 12; paragraph.firstLineHeadIndent = 12}
            let inline = run.inlinePresentationIntent ?? []
            let code = codeBlock || inline.contains(.code)
            var runFont = code ? NSFont.monospacedSystemFont(ofSize:max(10,font.pointSize-1),weight:.regular) : font
            if let level {runFont = .systemFont(ofSize:font.pointSize+CGFloat(max(1,7-level)),weight:.semibold)}
            if header || inline.contains(.stronglyEmphasized) {runFont = NSFontManager.shared.convert(runFont,toHaveTrait:.boldFontMask)}
            if inline.contains(.emphasized) {runFont = NSFontManager.shared.convert(runFont,toHaveTrait:.italicFontMask)}
            var attributes: [NSAttributedString.Key:Any] = [.font:runFont,.foregroundColor:quote ? NSColor.secondaryLabelColor : color,.paragraphStyle:paragraph]
            if !codeBlock && inline.contains(.code) {attributes[.inlineCode] = true}
            if inline.contains(.strikethrough) {attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue}
            if let link = run.link {attributes.merge(LinkAppearance.attributes(for:link,color:linkColor)) {_,link in link}}
            var value = String(parsed[run.range].characters)
            let formula = run.imageURL.flatMap { formulas[$0.absoluteString] }
            if let formula { value = formula.source }
            else if let image = run.imageURL {
                // 保留图片入口，不再丢弃 Markdown 图片地址；不把远程图片下载到本机。
                attributes.merge(LinkAppearance.attributes(for:image,color:linkColor)) {_,link in link}
                let description = value.replacingOccurrences(of:"\u{FFFC}",with:"").trimmingCharacters(in:.whitespacesAndNewlines)
                let name = image.lastPathComponent.isEmpty ? L10n.text(.tasks,"taskActivity.imageView") : image.lastPathComponent
                value = L10n.text(.conversation,"markdownText.render.text.2") + (description.isEmpty ? name : description)
            }
            let text: NSMutableAttributedString
            if renderFormulas, let formula, let math = formula.rendered(font: runFont, color: color) {
                if formula.display && column == nil { paragraph.alignment = .center }
                text = NSMutableAttributedString(string: prefix, attributes: attributes)
                let rendered = NSMutableAttributedString(attributedString: math)
                rendered.addAttributes(attributes, range: NSRange(location: 0, length: rendered.length))
                text.append(rendered)
            } else {
                text = NSMutableAttributedString(string:prefix+value,attributes:attributes)
            }
            if !prefix.isEmpty {text.removeAttribute(.inlineCode,range:NSRange(location:0,length:(prefix as NSString).length))}
            fragments.append(Fragment(block:block,table:tableID,code:codeID,text:text))
            if let id = codeID {
                let previous = codeBlocks[id]?.text ?? ""
                codeBlocks[id] = (codeLanguage,previous+value)
            }
            if let id = tableID, let row = tableRow, let column, var table = tables[id] {
                if table.cells[row] == nil {table.rows.append(row); table.cells[row] = [:]}
                if header {table.headers.insert(row)}
                let cell = table.cells[row]?[column] ?? NSMutableAttributedString(string:"")
                cell.append(text); table.cells[row]?[column] = cell; tables[id] = table
            }
            previousItem = itemID
        }
        let result = NSMutableAttributedString()
        let plain = NSMutableParagraphStyle(); plain.lineSpacing = lineSpacing; plain.paragraphSpacing = paragraphSpacing
        let base: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:color,.paragraphStyle:plain]
        var previousBlock: Int?, emittedTables = Set<Int>(), emittedCode = Set<Int>()
        for fragment in fragments {
            if let id = fragment.code,let code = codeBlocks[id] {
                guard emittedCode.insert(id).inserted else {continue}
                if result.length > 0 && !result.string.hasSuffix("\n") {result.append(NSAttributedString(string:"\n",attributes:base))}
                result.append(CodeBlockRendering.render(code.text,language:code.language,font:font))
                result.append(NSAttributedString(string:"\n",attributes:base)); previousBlock = nil
            } else if let id = fragment.table, let table = tables[id] {
                guard emittedTables.insert(id).inserted else {continue}
                if result.length > 0 && !result.string.hasSuffix("\n") {result.append(NSAttributedString(string:"\n",attributes:base))}
                result.append(renderTable(table,font:font,color:color,lineSpacing:lineSpacing))
                // 单元格必须以自己的段落样式结束，随后恢复普通段落，避免后文落入最后一格。
                result.append(NSAttributedString(string:"\n",attributes:base))
                previousBlock = nil
            } else {
                if fragment.block != previousBlock && result.length > 0 && !result.string.hasSuffix("\n") {
                    var attributes = result.attributes(at:result.length-1,effectiveRange:nil)
                    attributes.removeValue(forKey:.inlineCode)
                    result.append(NSAttributedString(string:"\n",attributes:attributes))
                }
                result.append(fragment.text); previousBlock = fragment.block
            }
        }
        // 裸网址同样可点击；已有 Markdown 链接及代码区域保持原语义。
        if let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in:result.string,range:NSRange(location:0,length:result.length)) {
                guard let url = match.url,["https","http","mailto"].contains(url.scheme?.lowercased() ?? "") else {continue}
                var literal = false
                result.enumerateAttributes(in:match.range) {attributes,_,_ in
                    if attributes[.link] != nil || attributes[.inlineCode] != nil ||
                       (attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.isEmpty == false {literal = true}
                }
                if !literal {result.addAttributes(LinkAppearance.attributes(for:url,color:linkColor),range:match.range)}
            }
        }
        return result
    }

    private static func renderTable(_ content: TableContent, font: NSFont, color: NSColor, lineSpacing: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        guard !content.columns.isEmpty else {return result}
        let table = MarkdownTable()
        table.rowCount = content.rows.count
        table.numberOfColumns = content.columns.count; table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.setContentWidth(100,type:.percentageValueType)
        // 同一行各格的上沿对齐，即使上一行的单元格换行数不同。
        var topBorder: NSColor?
        for (rowIndex,rowID) in content.rows.enumerated() {
            for (columnIndex,column) in content.columns.enumerated() {
                let block = NSTextTableBlock(table:table,startingRow:rowIndex,rowSpan:1,startingColumn:columnIndex,columnSpan:1)
                block.setWidth(6, type: .absoluteValueType, for: .padding)
                if columnIndex > 0 {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minX)
                    block.setBorderColor(.separatorColor, for: .minX)
                }
                if let topBorder {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                    block.setBorderColor(topBorder, for: .minY)
                }
                // 顶部对齐在 SDK 26/27 中的 Swift 名称不同，原始值均为 0。
                block.verticalAlignment = NSTextBlock.VerticalAlignment(rawValue:0)!
                let paragraph = NSMutableParagraphStyle()
                paragraph.textBlocks = [block]; paragraph.lineSpacing = lineSpacing; paragraph.paragraphSpacing = 0
                paragraph.lineBreakMode = .byWordWrapping
                switch column.alignment {
                case .left: paragraph.alignment = .left
                case .center: paragraph.alignment = .center
                case .right: paragraph.alignment = .right
                @unknown default: paragraph.alignment = .left
                }
                let cell = NSMutableAttributedString(string:"")
                if let value = content.cells[rowID]?[columnIndex] {cell.append(value)}
                cell.append(NSAttributedString(string:"\n",attributes:[.font:font,.foregroundColor:color]))
                cell.addAttribute(.paragraphStyle,value:paragraph,range:NSRange(location:0,length:cell.length))
                result.append(cell)
            }
            topBorder = content.headers.contains(rowID) ? .tertiaryLabelColor : .separatorColor
        }
        return result
    }
}
