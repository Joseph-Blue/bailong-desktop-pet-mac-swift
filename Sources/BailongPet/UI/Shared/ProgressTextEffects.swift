import SwiftUI

// 标题扫光与概览循环共用动态效果策略；不参与正文布局、滚动和历史数据。
enum ProgressTextEffects {
    static var enabled:Bool {PetPreferences.shared.bool("bubbleMotion") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}
    static let speed:CGFloat = 28
    static let marqueeDelay:CFTimeInterval = 0.5
    private static let sweepSteps = 16
    private struct PaletteKey:Hashable {
        let fontName:String
        let pointSize:CGFloat
        let dark:Bool
        let highContrast:Bool
        let r:Int, g:Int, b:Int
    }
    private struct SweepPalette {
        let attributes:[[NSAttributedString.Key:Any]]
        let prototypes:[NSAttributedString]
    }
    private static var palettes = [PaletteKey:SweepPalette]()
    private static var paletteOrder = [PaletteKey]()

    static func sweepTick(elapsed:Double) -> Int {
        guard enabled else {return -1}
        let phase = elapsed.truncatingRemainder(dividingBy:4)
        guard phase >= 0,phase < 1.2 else {return -1}
        return Int((phase/1.2)*36)
    }

    private static func cachedPalette(font:NSFont,appearance:NSAppearance) -> SweepPalette {
        let resolved = AppAppearance.resolvedColor(.labelColor,for:appearance)
        let label = (NSColor(cgColor:resolved) ?? .labelColor).usingColorSpace(.sRGB) ?? .labelColor
        let dark = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let key = PaletteKey(fontName:font.fontName,pointSize:font.pointSize,dark:dark,highContrast:highContrast,
                             r:Int((label.redComponent*255).rounded()),g:Int((label.greenComponent*255).rounded()),b:Int((label.blueComponent*255).rounded()))
        if let existing = palettes[key] {return existing}
        let base = label.withAlphaComponent(1)
        let sweepAmount = highContrast ? 0.18 : 0.30
        let target:NSColor = dark ? .black : .white
        var attributes = [[NSAttributedString.Key:Any]]()
        var prototypes = [NSAttributedString]()
        attributes.reserveCapacity(sweepSteps+1)
        prototypes.reserveCapacity(sweepSteps+1)
        for step in 0...sweepSteps {
            let fraction = sweepAmount*Double(step)/Double(sweepSteps)
            let color = step == 0 ? base : (base.blended(withFraction:fraction,of:target) ?? base)
            let dict:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:color]
            attributes.append(dict)
            // 持有固定档位原型，防止 UIFoundation 全局弱属性字典哈希表堆积 tombstone。
            prototypes.append(NSAttributedString(string:" ",attributes:dict))
        }
        let created = SweepPalette(attributes:attributes,prototypes:prototypes)
        if paletteOrder.count >= 12,let oldest = paletteOrder.first {
            paletteOrder.removeFirst(); palettes.removeValue(forKey:oldest)
        }
        paletteOrder.append(key); palettes[key] = created
        return created
    }

    static func heading(_ text:String,font:NSFont,appearance:NSAppearance,elapsed:Double,frame:String) -> NSAttributedString {
        let palette = cachedPalette(font:font,appearance:appearance)
        let value = NSMutableAttributedString(attributedString:InlineStatusLayout.braille(frame,font:font,color:AppAccent.foregroundColor))
        value.append(NSAttributedString(string:" ",attributes:palette.attributes[0]))
        value.append(title(text,font:font,appearance:appearance,elapsed:elapsed))
        return value
    }
    // 标题可独立扫光，盲文仍由所在视图单独绘制，不改变字宽或位置。
    static func title(_ text:String,font:NSFont,appearance:NSAppearance,elapsed:Double) -> NSAttributedString {
        let palette = cachedPalette(font:font,appearance:appearance)
        guard enabled else {return NSAttributedString(string:text,attributes:palette.attributes[0])}
        let phase = elapsed.truncatingRemainder(dividingBy:4)
        guard phase >= 0,phase < 1.2,!text.isEmpty else {
            return NSAttributedString(string:text,attributes:palette.attributes[0])
        }
        // 保留黑／白底字，扫过时向反方向的灰色按离散档位过渡；不靠透明度制造变化。
        let value = NSMutableAttributedString(string:text,attributes:palette.attributes[0])
        let center = -0.25+1.5*(phase/1.2)
        let count = max(1,text.count-1)
        var offset = 0
        for (index,character) in text.enumerated() {
            let length = (String(character) as NSString).length
            let distance = (Double(index)/Double(count)-center)/0.18
            let level = min(sweepSteps,max(0,Int((exp(-distance*distance)*Double(sweepSteps)).rounded())))
            if level > 0 {
                value.setAttributes(palette.attributes[level],range:NSRange(location:offset,length:length))
            }
            offset += length
        }
        return value
    }
}

/// Task timers update only the text runs which actually changed.
final class ProgressLabel: ObservableObject {
    @Published var attributedStringValue = NSAttributedString()
    var stringValue: String {
        get { attributedStringValue.string }
        set { if !attributedStringValue.isEqual(to:NSAttributedString(string:newValue)) {
            attributedStringValue = NSAttributedString(string:newValue)
        } }
    }
    var font = NSFont.systemFont(ofSize:13) { willSet { if newValue != font { objectWillChange.send() } } }
    var textColor = NSColor.labelColor { willSet { if newValue != textColor { objectWillChange.send() } } }
    var isHidden = false
    let anchor: NSView
    init(_ text: String = "", anchor: NSView = NSView()) {
        self.anchor = anchor
        attributedStringValue = NSAttributedString(string:text)
    }
    var text: Text { Text(AttributedString(attributedStringValue)).font(Font(font)) }
    var fittingWidth: CGFloat { ceil((stringValue as NSString).size(withAttributes:[.font:font]).width) }
    var hasTruncatedText: Bool { anchor.bounds.width > 0 && fittingWidth > anchor.bounds.width }
}

struct ProgressLabelText: View {
    @ObservedObject var label: ProgressLabel
    var lineLimit: Int? = 1
    var body: some View {
        label.text.foregroundStyle(Color(nsColor:label.textColor))
            .lineLimit(lineLimit).frame(maxWidth:.infinity,alignment:.leading)
            .background(FlexibleNativeControl(view:label.anchor).allowsHitTesting(false))
    }
}

struct ProgressWatch: View {
    @ObservedObject var label: ProgressLabel
    var symbol = "stopwatch"
    var body: some View {
        Image(systemName:symbol).resizable().scaledToFit().foregroundStyle(Color(nsColor:label.textColor))
            .accessibilityHidden(true)
    }
}

final class ProgressMarquee: ObservableObject {
    var stringValue = "" { willSet { if newValue != stringValue { objectWillChange.send() } } }
    var font = NSFont.systemFont(ofSize:11) { willSet { if newValue != font { objectWillChange.send() } } }
    var textColor = NSColor.secondaryLabelColor { willSet { if newValue != textColor { objectWillChange.send() } } }
    @Published private(set) var active = false
    var isHidden = true
    let anchor = NSView()
    var textOverflows: Bool {
        anchor.bounds.width > 0 && (stringValue as NSString).size(withAttributes:[.font:font]).width > anchor.bounds.width
    }
    func start() { if !active { active = true } }
    func stop() { if active { active = false } }
}

struct MarqueeText: View {
    @ObservedObject var model: ProgressMarquee
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var motion = PetPreferences.shared.bool("bubbleMotion")
    var body: some View {
        GeometryReader { geometry in
            let font = model.font, text = model.stringValue, width = geometry.size.width
            let overflow = (text as NSString).size(withAttributes:[.font:font]).width > width
            let line = text + "　·　"
            let cycle = (line as NSString).size(withAttributes:[.font:font]).width
            let animate = overflow && model.active && motion && !reduceMotion
            Group {
                if animate && cycle > 0 {
                    ScrollingProgressLine(line:line,cycle:cycle).id(line + font.fontName + String(describing:font.pointSize))
                } else { Text(verbatim:text).fixedSize() }
            }.font(Font(font)).foregroundStyle(Color(nsColor:model.textColor))
                .frame(width:width,height:geometry.size.height,alignment:.leading).clipped()
                .mask {
                    if overflow {
                        LinearGradient(stops:[.init(color:.white,location:0),.init(color:.white,location:max(0,1-16/max(1,width))),.init(color:.clear,location:1)],
                            startPoint:.leading,endPoint:.trailing)
                    } else { Color.white }
                }
        }.accessibilityElement(children:.ignore).accessibilityLabel(model.stringValue)
            .background(FlexibleNativeControl(view:model.anchor).allowsHitTesting(false))
            .onReceive(NotificationCenter.default.publisher(for:PetPreferences.didChange)) { _ in motion = PetPreferences.shared.bool("bubbleMotion") }
    }
}

private struct ScrollingProgressLine: View {
    let line: String, cycle: CGFloat
    @ViewState private var scrolling = false
    var body: some View {
        HStack(spacing:0) { Text(verbatim:line); Text(verbatim:line) }
            .fixedSize().offset(x:scrolling ? -cycle : 0)
            .task {
                do { try await Task.sleep(for:.seconds(ProgressTextEffects.marqueeDelay)) } catch { return }
                withAnimation(.linear(duration:cycle/ProgressTextEffects.speed).repeatForever(autoreverses:false)) { scrolling = true }
            }
    }
}

final class ActivitySymbol: ObservableObject {
    @Published var activity: TaskActivity?
    @Published var pointSize: CGFloat = 15
    @Published var textColor = NSColor.labelColor
    @Published var pulsing = false
    var layoutSize: NSSize { NSSize(width:pointSize*(activity?.outcome == nil ? 1 : 1.95),height:pointSize) }
    func update(_ activity:TaskActivity?,pointSize:CGFloat) {
        if self.activity != activity { self.activity = activity }
        if self.pointSize != pointSize { self.pointSize = pointSize }
    }
}

struct ActivitySymbolImage: View {
    @ObservedObject var model: ActivitySymbol
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing:model.pointSize/5) {
            if let activity = model.activity {
                Image(systemName:activity.symbolName).resizable().scaledToFit()
                    .foregroundStyle(Color(nsColor:model.textColor)).frame(width:model.pointSize,height:model.pointSize)
                    .symbolEffect(.pulse,options:.repeating,isActive:model.pulsing && !reduceMotion)
                if let result = activity.outcome {
                    Image(systemName:result.symbol).resizable().scaledToFit()
                        .foregroundStyle(Color(nsColor:result == .declined ? StatusTextColor.orange : StatusTextColor.red))
                        .frame(width:model.pointSize*0.75,height:model.pointSize*0.75)
                }
            }
        }.accessibilityElement(children:.ignore).accessibilityLabel(model.activity?.title ?? "")
    }
}

enum TaskActivityAppearance {
    static func color(_ activity:TaskActivity?) -> NSColor {
        if activity?.kind == .attention || activity?.outcome == .declined {return StatusTextColor.orange}
        if activity?.outcome == .failed {return StatusTextColor.red}
        switch activity?.statusSymbol {
        case "wifi.exclamationmark":return StatusTextColor.orange
        case "wifi":return StatusTextColor.green
        case "wifi.slash":return StatusTextColor.red
        default:return activity?.kind == .status ? StatusTextColor.red : StatusTextColor.secondary
        }
    }
    static func apply(_ activity:TaskActivity?,icon:ActivitySymbol,text:ProgressMarquee? = nil,visible:Bool) {
        let color = color(activity)
        if let text, text.textColor != color { text.textColor = color }
        let ink: NSColor = text != nil || activity?.kind == .status || activity?.kind == .attention ? color : .labelColor
        if icon.textColor != ink { icon.textColor = ink }
        let pulse = visible && activity?.statusSymbol == "wifi.exclamationmark" && ProgressTextEffects.enabled
        if icon.pulsing != pulse { icon.pulsing = pulse }
    }
    static func stop(_ icon:ActivitySymbol) { if icon.pulsing { icon.pulsing = false } }
}
