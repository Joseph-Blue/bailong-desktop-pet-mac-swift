import SwiftUI
import Combine

// 两个聊天入口共享偏好；模型与可用思考档位均来自 app-server。
final class ModelSelector: ModelSummaryButton, NSPopoverDelegate {
    let settings: ChatModelSettings
    private let popover = AnchoredPopover()
    var onSummaryChange:() -> Void = {}
    init(_ settings: ChatModelSettings) {
        self.settings = settings; super.init(frame:.zero)
        popover.delegate = self
        image = NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil); imagePosition = .imageTrailing
        target = self; action = #selector(openChoices)
        setAccessibilityLabel(L10n.text(.conversation,"modelSelector.text"))
        NotificationCenter.default.addObserver(self,selector:#selector(updateTitle),name:ChatModelSettings.changed,object:settings)
        updateTitle()
    }
    required init?(coder:NSCoder) {fatalError()}
    @objc private func updateTitle() {
        let summary = ModelPresentation.summary(model:settings.currentModelID ?? L10n.text(.conversation,"modelSelector.summary"),displayName:settings.currentModel?.displayName,
            effort:settings.effortTitle,provider:settings.summaryProvider)
        let speed = settings.speed
        let changed = setSummary(summary,speed:speed,providerIcon:AppIcons.apiProvider(settings.providerIconID))
        var details = [summary,settings.providerTitle.map {L10n.text(.conversation,"modelSelector.updateTitle.text")+$0}].compactMap {$0}.joined(separator:"\n")
        if speed != .standard {details += L10n.text(.conversation,"composerControls.update.text.5")+speed.title}
        setHoverHelp(details) { [weak self] in
            speed != .standard || self?.hasTruncatedTitle == true
        }
        if changed {onSummaryChange()}
    }
    func closeChoices() {popover.performClose(nil)}
    func popoverDidClose(_ notification:Notification) {
        popover.contentViewController = nil
    }
    func containsInteraction(at point: NSPoint, window: NSWindow?) -> Bool {
        guard popover.isShown else{return false}
        if let panel = popover.contentViewController?.view.window, panel.frame.contains(point) {return true}
        // 模型下拉菜单由 AppKit 单独呈现，仍属于这个输入气泡的操作。
        return window.map {$0.level >= .popUpMenu} ?? false
    }
    @objc private func openChoices() {
        if popover.isShown {popover.performClose(nil); return}
        settings.onLoad(false)
        let available = window?.screen?.visibleFrame.size ?? NSSize(width:1024,height:768)
        let controls = ModelSelectorContent(settings,fontSize:font?.pointSize ?? 13,
            maximumSize:NSSize(width:max(1,available.width-48),height:max(1,available.height-80)))
        controls.onResize = { [weak self] size in
            guard let self,self.popover.contentSize != size else {return}
            self.popover.contentSize = size
        }
        popover.contentViewController = controls; popover.behavior = .transient; popover.animates = DisclosureMotion.enabled
        _ = controls.view; popover.contentSize = controls.preferredContentSize
        // 使用 AppKit 的视图边界锚点，弹窗随按钮的实际尺寸更新位置。
        popover.show(relativeTo:.zero,of:self,preferredEdge:.maxY)
    }
}
extension ChatModelSettings: ObservableObject {
    var objectWillChange: Publishers.Map<NotificationCenter.Publisher,Void> {
        NotificationCenter.default.publisher(for:Self.changed,object:self).map { _ in () }
    }
}

final class ModelSelectorContent: NSHostingController<ModelChoicesView> {
    var onResize: (NSSize) -> Void = { _ in }
    init(_ settings: ChatModelSettings,fontSize:CGFloat = 13,maximumSize:NSSize = NSSize(width:900,height:700)) {
        super.init(rootView: ModelChoicesView(settings:settings,fontSize:fontSize,maximumSize:maximumSize))
        sizingOptions = [.preferredContentSize]
        preferredContentSize = view.fittingSize
    }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }
    override var preferredContentSize: NSSize {
        didSet { if preferredContentSize != oldValue { onResize(preferredContentSize) } }
    }
}

struct ModelChoicesView: View {
    @ObservedObject var settings: ChatModelSettings
    let fontSize: CGFloat
    let maximumSize: CGSize
    @ViewState private var effortDraft: Double?
    private func text(_ key:String) -> String { L10n.text(.conversation,"modelSelector." + key) }

    private var contentWidth: CGFloat {
        let font = NSFont.systemFont(ofSize:fontSize)
        let titles = [settings.defaultTitle] + settings.models.map(\.displayName)
        let menuWidth = titles.map { ($0 as NSString).size(withAttributes:[.font:font]).width }.max() ?? 0
        return min(maximumSize.width,max(460 * fontSize / 13,menuWidth + 60))
    }

    var body: some View {
        ViewThatFits(in:.vertical) {
            controls.fixedSize(horizontal:false,vertical:true)
            ScrollView { controls }
        }.frame(width:contentWidth).frame(maxHeight:maximumSize.height).fixedSize(horizontal:false,vertical:true)
        .modifier(PetAccentTint())
    }
    private var controls: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(text("heading")).fontWeight(.semibold)
            Picker(text("heading"),selection:Binding(get:{ settings.models.first(where: { $0.model == settings.selectedModel })?.model ?? "" },set:{ settings.chooseModel($0.isEmpty ? nil : $0) })) {
                Text(settings.defaultTitle).tag("")
                ForEach(settings.models,id:\.model) { model in Text(model.displayName).tag(model.model) }
            }.labelsHidden().disabled(settings.loading || settings.providerMismatch)
            HStack {
                Text(text("refreshControls.text") + settings.effortTitle).fontWeight(.semibold).foregroundStyle(Color(nsColor:AppAccent.foregroundColor))
                Spacer()
                if settings.availableSpeeds.contains(.ultrafast) {
                    Picker(text("speed"),selection:Binding(get:{ settings.speed },set:settings.chooseSpeed)) {
                        ForEach(settings.availableSpeeds,id:\.self) { speed in
                            Label { Text(speed.title) } icon: { if let icon = speed.icon { Image(nsImage:icon) } }.tag(speed)
                        }
                    }.labelsHidden().fixedSize().disabled(settings.loading)
                        .help(settings.currentModel?.tier(for:settings.speed)?.description ?? "")
                } else {
                    Toggle(isOn:Binding(get:{ settings.speed == .fast },set:{ settings.chooseSpeed($0 ? .fast : .standard) })) {
                        Label(text("speedLabel"),systemImage:"bolt")
                    }.toggleStyle(.switch).controlSize(.small)
                        .disabled(settings.loading || !settings.availableSpeeds.contains(.fast))
                        .help(text(settings.availableSpeeds.contains(.fast) ? "speedHelp" : "speedHelp.2"))
                }
            }
            let options = settings.supportedEfforts
            if options.count > 1 {
                let current = options.firstIndex { $0.reasoningEffort == settings.currentEffort } ?? 0
                AccentSlider(text("loadView.text"), value:Binding(get:{ effortDraft ?? Double(current) },set:{ effortDraft = $0 }),
                    range:0...Double(options.count-1),step:1,ticks:options.count,snapsToTicks:true,editingChanged:{ editing in
                        if !editing,let effortDraft {
                            let index = Int(effortDraft.rounded())
                            if options.indices.contains(index) { settings.chooseEffort(options[index].reasoningEffort) }
                            self.effortDraft = nil
                        }
                    }).disabled(settings.loading)
                HStack(spacing:2) {
                    ForEach(Array(options.enumerated()),id:\.element.reasoningEffort) { index,option in
                        if index > 0 { Spacer(minLength:2) }
                        Text(ChatModelSettings.effortName(option.reasoningEffort)).font(.caption)
                            .foregroundStyle(index == Int(effortDraft ?? Double(current)) ? Color(nsColor:AppAccent.foregroundColor) : Color.secondary)
                    }
                }
            }
            Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button(text("refresh")) { settings.onLoad(true) }
                Spacer()
                Button(text("sync")) { settings.syncWithCodex() }.buttonStyle(.borderedProminent)
            }.disabled(settings.loading)
        }.font(.system(size:fontSize)).padding(16)
    }
    private var explanation: String {
        if settings.loading { return text("refreshControls.text.2") }
        if let error = settings.error { return text("refreshControls.text.3") + error }
        if settings.providerMismatch { return text("refreshControls.text.4") }
        return settings.supportedEfforts.isEmpty ? text("refreshControls.text.5") : settings.effortExplanation
    }
}
