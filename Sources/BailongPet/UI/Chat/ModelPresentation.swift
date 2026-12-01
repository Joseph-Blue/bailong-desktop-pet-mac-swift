import SwiftUI

enum ModelPresentation {
    static func name(_ id:String,displayName:String? = nil) -> String {
        if let displayName,!displayName.isEmpty {return displayName}
        guard id.hasPrefix("gpt-") else {return id}
        // 只规范显示大小写，原模型 ID 继续用于读取及发送。
        return id.split(separator:"-",omittingEmptySubsequences:false).enumerated().map {index,part in
            index == 0 ? "GPT" : part.prefix(1).uppercased()+part.dropFirst()
        }.joined(separator:"-")
    }
    static func provider(_ id:String?,name:String? = nil,usesChatGPTAccount:Bool = false) -> String? {
        if id == "openai",usesChatGPTAccount {return nil}
        if let name,!name.isEmpty {return name}
        switch id?.lowercased() {
        case "openai":return "OpenAI"
        case "amazonbedrock","amazon-bedrock","bedrock":return "Bedrock"
        case "gcp","google","vertex","vertexai":return "Vertex AI"
        default:return id
        }
    }
    static func summary(model:String,displayName:String? = nil,effort:String,provider:String? = nil) -> String {
        [provider,name(model,displayName:displayName),effort].compactMap {$0}.joined(separator:" · ")
    }
}

extension ChatSpeed {
    var icon:NSImage? {
        switch self {
        case .standard:return nil
        case .fast:return NSImage(systemSymbolName:"bolt",accessibilityDescription:title)
        case .ultrafast:return Self.doubleBolt
        }
    }
    private static let doubleBolt:NSImage? = {
        guard let bolt = NSImage(systemSymbolName:"bolt",accessibilityDescription:nil) else {return nil}
        let size = bolt.size, offset = size.width*0.77
        let image = NSImage(size:NSSize(width:size.width+offset,height:size.height),flipped:false) {_ in
            bolt.draw(in:NSRect(origin:.zero,size:size))
            bolt.draw(in:NSRect(origin:NSPoint(x:offset,y:0),size:size))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = ChatSpeed.ultrafast.title
        return image
    }()
}

enum ModelSummaryLayout {
    static let maximumModelWidth:CGFloat = 320
    static let minimumModelWidth:CGFloat = 180
    static let maximumStatusFraction:CGFloat = 0.55

    static func arrange(available:CGFloat,statusWidth:CGFloat,desiredModelWidth:CGFloat) -> (modelWidth:CGFloat,statusInline:Bool) {
        let usable = max(1,available)
        let desired = max(1,min(maximumModelWidth,desiredModelWidth))
        guard statusWidth > 0 else {return (desired,false)}
        let minimum = min(minimumModelWidth,desired)
        let canInline = statusWidth <= floor(usable*maximumStatusFraction) && statusWidth+minimum <= usable
        guard canInline else {return (desired,false)}
        return (max(minimum,min(desired,usable-statusWidth)),true)
    }
}

// 两类会话共用模型摘要的尺寸、字体和图标，只有可编辑的模型选择器提供操作。
class ModelSummary: NSObject, ObservableObject {
    let anchor = NSView()
    private(set) var title = "", speed = ChatSpeed.standard
    private(set) var providerIcon: NSImage?
    var font = NSFont.systemFont(ofSize:13) { didSet { if font != oldValue { objectWillChange.send() } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { objectWillChange.send() } } }
    var accessibilityTitle = "" { didSet { if accessibilityTitle != oldValue { objectWillChange.send() } } }
    var maximumLayoutWidth: CGFloat = ModelSummaryLayout.maximumModelWidth
    var contentWidth: CGFloat {
        let iconWidth = (providerIcon == nil ? 0 : font.pointSize+4) + (speed == .standard ? 0 : font.pointSize*(speed == .ultrafast ? 1.5 : 1)+4)
        return ceil((title as NSString).size(withAttributes:[.font:font]).width + iconWidth + font.pointSize + 24)
    }
    var naturalLayoutWidth: CGFloat { min(ModelSummaryLayout.maximumModelWidth,contentWidth) }
    var layoutWidth: CGFloat { min(maximumLayoutWidth,naturalLayoutWidth) }
    @discardableResult func setSummary(_ text:String,speed:ChatSpeed,providerIcon:NSImage? = nil) -> Bool {
        guard title != text || self.speed != speed || self.providerIcon !== providerIcon else { return false }
        objectWillChange.send()
        title = text; self.speed = speed; self.providerIcon = providerIcon
        return true
    }
}

struct ModelSummaryControl: View {
    @ObservedObject var model: ModelSummary
    var open: (() -> Void)?
    private var label: some View {
        HStack(spacing:4) {
            if let icon = model.providerIcon { Image(nsImage:icon).resizable().scaledToFit().frame(width:model.font.pointSize,height:model.font.pointSize) }
            if let icon = model.speed.icon { Image(nsImage:icon).resizable().scaledToFit()
                .frame(width:model.font.pointSize*(model.speed == .ultrafast ? 1.5 : 1),height:model.font.pointSize) }
            Text(model.title).lineLimit(1).truncationMode(.tail)
            Image(systemName:open == nil ? "lock" : "chevron.down")
        }.font(Font(model.font))
    }
    var body: some View {
        Group {
            if let open { Button(action:open) { label }.disabled(!model.isEnabled) }
            else { label }
        }.background(FlexibleNativeControl(view:model.anchor).allowsHitTesting(false))
            .accessibilityElement(children:.combine).accessibilityLabel(model.accessibilityTitle)
            .accessibilityValue((model.speed == .standard ? "" : model.speed.title+" · ")+model.title)
    }
}
