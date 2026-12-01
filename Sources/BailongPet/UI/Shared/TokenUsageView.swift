import AppKit

enum TokenUsageDetailText {
    static func render(_ usage:TokenUsage,format:TokenCountFormat,font:NSFont,color:NSColor,scale:CGFloat = 1) -> (text:NSAttributedString,width:CGFloat) {
        let rows = usage.detailRows(format:format)
        func columnWidth(_ values:[String]) -> CGFloat {
            ceil(values.map {($0 as NSString).size(withAttributes:[.font:font]).width}.max() ?? 0)
        }
        let valueTab = columnWidth(rows.map(\.label))+12*scale
        let unitTab = valueTab+columnWidth(rows.map(\.number))+12*scale
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 3*scale
        paragraph.tabStops = [NSTextTab(textAlignment:.left,location:valueTab),NSTextTab(textAlignment:.left,location:unitTab)]
        let value = rows.map {$0.label+"\t"+$0.number+"\t"+$0.unit}.joined(separator:"\n")
        let text = NSAttributedString(string:value,attributes:[.font:font,.foregroundColor:color,.paragraphStyle:paragraph])
        return (text,unitTab+columnWidth(rows.map(\.unit)))
    }
}
