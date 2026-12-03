import AppKit

// 为整页预留精确行高，滚动时仅给视口及其上下缓冲区挂载操作栏。
final class HistoryTranscriptFooters {
    private struct Row {
        let content: TranscriptActions
        let range: NSRange
        let height: CGFloat
    }
    private var rows = [Row]()
    private var mounted = [Int:TranscriptActionBar]()
    private var measuringBar: TranscriptActionBar?
    private var measuredWidth: CGFloat?
    private var expanded = false
    private var format = TokenCountFormat.full
    var hasRows: Bool { !rows.isEmpty }

    func invalidateMeasurements() { measuredWidth = nil }

    func measure(in storage:NSTextStorage, width:CGFloat, reserve:(CGFloat,NSRange) -> Void) {
        let preferences = PetPreferences.shared
        let nextExpanded = preferences.bool(PetPreferences.tokenDetailsKey)
        let nextFormat = preferences.tokenCountFormat
        guard measuredWidth != width || expanded != nextExpanded || format != nextFormat else {return}
        measuredWidth = width
        expanded = nextExpanded
        format = nextFormat
        rows.removeAll(keepingCapacity:true)
        storage.enumerateAttribute(.transcriptActions,in:NSRange(location:0,length:storage.length)) { value,range,_ in
            guard let content = value as? TranscriptActions else {return}
            let bar = measuringBar ?? TranscriptActionBar(content)
            measuringBar = bar
            bar.configure(content,expanded:expanded,format:format)
            rows.append(Row(content:content,range:range,height:bar.arrange(width:width)))
        }
        for row in rows {reserve(row.height,row.range)}
        if rows.isEmpty { clear() }
    }

    private func frame(for row:Row,in text:NSTextView,manager:NSLayoutManager,width:CGFloat) -> NSRect {
        let glyph = manager.glyphIndexForCharacter(at:row.range.location)
        let line = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
        return NSRect(x:line.minX+text.textContainerOrigin.x+(text.textContainer?.lineFragmentPadding ?? 0),
                      y:line.midY+text.textContainerOrigin.y-row.height/2,width:width,height:row.height)
    }

    func bottom(of content:TranscriptActions,in text:NSTextView) -> CGFloat? {
        guard let row = rows.first(where:{ $0.content.id == content.id }),
              let manager = text.layoutManager,let width = measuredWidth else {return nil}
        return frame(for:row,in:text,manager:manager,width:width).maxY
    }

    func display(in text:NSTextView) {
        guard let width = measuredWidth, let manager = text.layoutManager, let container = text.textContainer,
              !rows.isEmpty else {return}
        let origin = text.textContainerOrigin
        let viewport = text.visibleRect
        let area = viewport.insetBy(dx:0,dy:-min(120,viewport.height / 3))
        let glyphs = manager.glyphRange(forBoundingRect:area.offsetBy(dx:-origin.x,dy:-origin.y),in:container)
        let characters = manager.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
        let visible = rows.filter {NSIntersectionRange($0.range,characters).length > 0}
        let wanted = Set(visible.map { $0.range.location })
        var spare = mounted.filter { !wanted.contains($0.key) }.map(\.value)
        mounted = mounted.filter { wanted.contains($0.key) }
        for row in visible {
            let index = row.range.location
            let bar = mounted[index] ?? spare.popLast() ?? TranscriptActionBar(row.content)
            bar.configure(row.content,expanded:expanded,format:format)
            let rect = frame(for:row,in:text,manager:manager,width:width)
            if bar.frame != rect {bar.frame = rect}
            if bar.superview == nil {text.addSubview(bar)}
            mounted[index] = bar
        }
        for bar in spare {bar.removeFromSuperview()}
    }

    func clear() {
        for bar in mounted.values {bar.removeFromSuperview()}
        mounted.removeAll()
        rows.removeAll()
        measuringBar = nil
        measuredWidth = nil
    }
}
