import AppKit
import JavaScriptCore

struct MarkdownFormula {
    let source: String
    let expression: String
    let display: Bool

    static let sourceKey = NSAttributedString.Key("BailongLaTeXSource")
    private static let delimiters = try! NSRegularExpression(pattern: #"\\[\[\]()]|\${1,2}"#)

    static func hasDelimiter(_ source: String) -> Bool {
        source.contains("$") || source.contains("\\(") || source.contains("\\[")
    }

    static func prepare(_ source: String, parsed: AttributedString) -> (String, [String:Self]) {
        let text = source as NSString
        let literals = parsed.runs.compactMap { run -> NSRange? in
            let fenced = run.presentationIntent?.components.contains {
                if case .codeBlock = $0.kind { return true }
                return false
            } == true
            guard fenced || run.inlinePresentationIntent?.contains(.code) == true || run.link != nil || run.imageURL != nil,
                  let position = run.markdownSourcePosition else { return nil }
            return NSRange(position, in: source)
        }
        var opening: (range: NSRange, close: String, display: Bool, end: Int)?
        var formulas = [String:Self](), replacements = [(NSRange,String)]()
        let prefix = "bailong-math:" + UUID().uuidString + "/"
        var literalIndex = 0
        for token in delimiters.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            let range = token.range, symbol = text.substring(with: range), end = NSMaxRange(range)
            while literalIndex < literals.count && NSMaxRange(literals[literalIndex]) <= range.location {
                if let open = opening, literals[literalIndex].location >= open.range.location { opening = nil }
                literalIndex += 1
            }
            if literalIndex < literals.count && NSIntersectionRange(literals[literalIndex], range).length > 0 {
                opening = nil
                continue
            }
            var back = range.location
            while back > 0 && text.character(at: back-1) == 92 { back -= 1 }
            guard (range.location-back).isMultiple(of: 2) else { continue }
            if let open = opening {
                if range.location >= open.end { opening = nil }
                else if symbol == open.close {
                    let bodyRange = NSRange(location: NSMaxRange(open.range), length: range.location-NSMaxRange(open.range))
                    let body = text.substring(with: bodyRange)
                    let closesCurrency = symbol == "$" && end < text.length && (48...57).contains(text.character(at:end))
                    if !body.isEmpty && (symbol != "$" || (body.last?.isWhitespace == false && !closesCurrency)) {
                        let span = NSUnionRange(open.range, range)
                        let key = prefix + String(formulas.count)
                        formulas[key] = Self(source: text.substring(with: span), expression: body, display: open.display)
                        let marker = "![formula](\(key))"
                        let line = text.lineRange(for: span)
                        let before = text.substring(with: NSRange(location: line.location, length: span.location-line.location))
                        let after = text.substring(with: NSRange(location: NSMaxRange(span), length: NSMaxRange(line)-NSMaxRange(span)))
                        let standalone = open.display && (before + after).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        replacements.append((span, standalone ? "\n\n" + marker + "\n\n" : marker))
                        opening = nil
                        continue
                    }
                    opening = nil
                } else { continue }
            }
            switch symbol {
            case "$":
                if end < text.length, !text.substring(with: NSRange(location:end,length:1)).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    opening = (range, "$", false, NSMaxRange(text.lineRange(for: range)))
                }
            case "$$": opening = (range, "$$", true, text.length)
            case "\\(": opening = (range, "\\)", false, NSMaxRange(text.lineRange(for: range)))
            case "\\[": opening = (range, "\\]", true, text.length)
            default: break
            }
        }
        let output = NSMutableString(string: source)
        for (range, marker) in replacements.reversed() { output.replaceCharacters(in: range, with: marker) }
        return (output as String, formulas)
    }

    func rendered(font: NSFont, color: NSColor) -> NSAttributedString? {
        guard let glyph = FormulaTypesetter.shared.glyph(expression, display: display) else { return nil }
        let unit = font.pointSize / 1000
        let size = NSSize(width: glyph.width * unit, height: glyph.height * unit)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            glyph.image.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceIn)
            context.endTransparencyLayer()
            return true
        }
        image.accessibilityDescription = source
        let attachment = FormulaAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: -glyph.depth * unit, width: size.width, height: size.height)
        let value = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        value.addAttribute(Self.sourceKey, value: source, range: NSRange(location: 0, length: value.length))
        return value
    }
}

private final class FormulaAttachment: NSTextAttachment {
    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect,
                                   glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        let factor = min(1, line.width / max(1, bounds.width))
        return NSRect(x: 0, y: bounds.minY * factor, width: bounds.width * factor, height: bounds.height * factor)
    }
}

final class FormulaTypesetter {
    final class Glyph {
        let image: NSImage, width: CGFloat, height: CGFloat, depth: CGFloat
        init?(result: JSValue) {
            guard let svg = result.forProperty("svg")?.toString(), let image = NSImage(data: Data(svg.utf8)) else { return nil }
            self.image = image
            width = result.forProperty("width").toDouble()
            height = result.forProperty("height").toDouble()
            depth = result.forProperty("depth").toDouble()
            guard width > 0, height > 0, width.isFinite, height.isFinite, depth.isFinite else { return nil }
        }
    }

    static let shared = FormulaTypesetter()
    private let cache = NSCache<NSString, Glyph>()
    private var renderer: JSValue?
    private let lock = NSLock()
    private let reclaimQueue = DispatchQueue(label: "bailong.formula.reclaim", qos: .utility)
    private let idleTimeout: TimeInterval
    private var idleReclaimWorkItem: DispatchWorkItem?
    private var reclaimGeneration: UInt64 = 0

    var hasActiveRenderer: Bool {
        lock.lock()
        defer { lock.unlock() }
        return renderer != nil
    }

    init(idleTimeout: TimeInterval = 30) {
        self.idleTimeout = idleTimeout
        cache.countLimit = 96
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    private func ensureRendererLocked() -> JSValue? {
        if let renderer { return renderer }
        let root = Bundle.main.bundleURL.pathExtension == "app" ? Paths.resources : Paths.project.appendingPathComponent("Resources")
        do {
            let js = try String(contentsOf: root.appendingPathComponent("MathJax/tex-svg.js"), encoding: .utf8)
            let loaded: JSValue? = autoreleasepool {
                guard let context = JSContext() else { return nil }
                context.evaluateScript(js)
                return context.objectForKeyedSubscript("renderPetFormula")
            }
            renderer = loaded
            return loaded
        } catch {
            NSLog("无法载入公式排版资源：%@", error.localizedDescription)
            renderer = nil
            return nil
        }
    }

    private func scheduleIdleReclaimLocked() {
        idleReclaimWorkItem?.cancel()
        reclaimGeneration &+= 1
        let generation = reclaimGeneration
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.reclaimGeneration == generation else { return }
            autoreleasepool {
                self.renderer = nil
            }
            self.idleReclaimWorkItem = nil
        }
        idleReclaimWorkItem = item
        reclaimQueue.asyncAfter(deadline: .now() + idleTimeout, execute: item)
    }

    func glyph(_ expression: String, display: Bool) -> Glyph? {
        let key = ((display ? "D" : "I") + expression) as NSString
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache.object(forKey: key) { return cached }
        guard let renderer = ensureRendererLocked() else { return nil }
        scheduleIdleReclaimLocked()
        return autoreleasepool {
            renderer.context.exception = nil
            guard let result = renderer.call(withArguments: [expression, display]), renderer.context.exception == nil,
                  let glyph = Glyph(result: result) else { return nil }
            cache.setObject(glyph, forKey: key, cost: result.forProperty("svg").toString().utf8.count)
            return glyph
        }
    }
}
