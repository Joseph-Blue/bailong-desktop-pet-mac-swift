import SwiftUI

struct BubbleTaskSummary: Equatable {
    let key:String, title:String, threadID:String?, status:String
    let start:Date
    let end:Date?
    var turnID:String? = nil
    var activity:TaskActivity? = nil
    var connectionFailed = false
    var directory = ""
    var fileEdits = [FileEditSummary]()
    var activityLine:String? {active && activity?.groupActivity.visible == true ? activity?.groupActivity.line : nil}
    var active:Bool {activeStatuses.contains(status)}
}

struct BubbleTaskOverview: Equatable {
    var tasks = [BubbleTaskSummary]()
    var status:String? = nil
}

// 平面列表嵌入气泡正文，整行可点击；不为每个任务添加卡片边框。
final class BubbleTaskList: NSView {
    override var isFlipped:Bool {true}
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    var provider:() -> BubbleTaskOverview = {BubbleTaskOverview()}
    var onResize:((CGFloat) -> Void)?
    private var timer:Timer?
    private var overview:BubbleTaskOverview?
    private var showsTaskInfo = false
    private var metadataLayoutDirty = false
    private var renderedWidth:CGFloat = -1
    private var recentLimit = 0
    private var rows = [BubbleTaskRow]()
    var hasPresentedDetails:Bool {rows.contains {$0.hasPresentedDetails}}
    private var tick = 0
    private let scale:CGFloat
    init(width:CGFloat,scale:CGFloat,provider:@escaping () -> BubbleTaskOverview) {
        self.scale = scale; self.provider = provider
        super.init(frame:NSRect(x:0,y:0,width:width,height:1))
        addSubview(host)
        rebuild()
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    func start() {
        stop(); rebuild()
        let timer = Timer(timeInterval:0.1,repeats:true) { [weak self] _ in
            guard let self else {return}; self.tick += 1
            if self.tick % 2 == 0 {self.rebuild()}
            let animated = ProgressTextEffects.enabled
            for row in self.rows where row.task.active {row.refresh(frame:animated ? self.tick % 10 : 0)}
        }
        self.timer = timer; RunLoop.main.add(timer,forMode:.common)
    }
    func stop() {timer?.invalidate(); timer = nil; rows.forEach {$0.stopMotion()}}
    private func rebuild() {
        var incoming = provider()
        incoming.tasks = incoming.tasks.map {task in
            var task = task; task.activity = task.activity?.groupActivity
            if task.activity?.visible != true {task.activity = nil}
            return task
        }
        let showInfo = PetPreferences.shared.bool("taskInfoBarEnabled")
        let limit = Int(PetPreferences.shared.number("recentTaskCount"))
        defer {
            let visible = showInfo && window?.isVisible == true && !isHiddenOrHasHiddenAncestor
            for row in rows {row.setMetadataVisible(visible && (row.isOnscreen || row.hasPresentedDetails))}
            if let monitor = TerminalMonitor.active,window?.isVisible == true,!isHiddenOrHasHiddenAncestor {
                for row in rows where row.task.active && row.isOnscreen {row.recordActivity(in:monitor)}
            }
        }
        guard incoming != overview || limit != recentLimit || showInfo != showsTaskInfo || metadataLayoutDirty || renderedWidth != bounds.width else { return }
        metadataLayoutDirty = false; renderedWidth = bounds.width
        overview = incoming; showsTaskInfo = showInfo; recentLimit = limit
        let previous = rows
        let active = incoming.tasks.filter(\.active)
        let recent = Array(incoming.tasks.filter { !$0.active }.prefix(limit))
        rows = (active + recent).map { task in
            let row = previous.first { $0.task.key == task.key && $0.task.start == task.start && $0.task.turnID == task.turnID }
                ?? BubbleTaskRow(task: task, scale: scale)
            row.onMetadataResize = { [weak self] in self?.metadataLayoutDirty = true }
            row.update(task)
            row.refresh(frame: tick % 10)
            return row
        }
        for removed in previous where !rows.contains(where: { $0 === removed }) { removed.stopMotion() }
        let content = VStack(alignment: .leading, spacing: 6 * scale) {
            section(L10n.text(.tasks,"overview.rebuild.text"), Array(rows.prefix(active.count)), empty: incoming.status ?? L10n.text(.tasks,"overview.empty"))
            section(L10n.text(.tasks,"overview.rebuild.text.2"), Array(rows.dropFirst(active.count)), empty: incoming.status ?? L10n.text(.tasks,"overview.empty.2"))
        }.frame(width: bounds.width, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        host.rootView = AnyView(content)
        let height = max(1,ceil(host.fittingSize.height))
        host.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        if frame.height != height { frame.size.height = height; onResize?(height) }
    }
    private func section(_ title: String, _ items: [BubbleTaskRow], empty: String) -> some View {
        let width = bounds.width
        return VStack(alignment: .leading, spacing: 2 * scale) {
            Text(title).font(.system(size: 12 * scale, weight: .medium))
            if items.isEmpty { Text(empty).font(.system(size: 11 * scale)).foregroundStyle(.secondary) }
            ForEach(items, id: \.task.key) { row in row.presentation(width: width) }
        }
    }
    deinit {stop()}
}

private final class BubbleTaskRow {
    let marker = NSView()
    var isOnscreen: Bool { marker.window?.isVisible == true && !marker.visibleRect.isEmpty }
    private(set) var task:BubbleTaskSummary
    let scale:CGFloat
    private let spinner = NSTextField(labelWithString:"⠋"), name = NSTextField(labelWithString:""), elapsed = NSTextField(labelWithString:"00:00")
    private let activity = ProgressMarqueeView(frame:.zero)
    private let activityIcon = TaskActivitySymbolView(frame:.zero)
    private let watch = NSImageView()
    private let stateIcon = NSImageView()
    private let jump = NSImageView()
    private var metadata:WorkspaceStatusView?
    private var hasGit = false
    private var renderedMetadataHeight: CGFloat = 0
    var onMetadataResize:() -> Void = {}
    private var titleHeight:CGFloat {20*scale}
    private var activityHeight:CGFloat {task.activityLine == nil ? 0 : 16*scale}
    private var metadataLineHeight:CGFloat {WorkspaceStatusView.compactButtonHeight*scale}
    private var metadataHeight:CGFloat {
        PetPreferences.shared.bool("taskInfoBarEnabled") && (hasGit || !task.fileEdits.isEmpty) ? (metadata?.fittingSize.height ?? metadataLineHeight) : 0
    }
    var hasPresentedDetails:Bool {metadata?.hasPresentedDetails == true}
    private var titleEffectStart = ProcessInfo.processInfo.systemUptime
    private var renderedSweep = Int.min
    private var renderedFrame = -1
    private var monitoredActivity:String?
    private var needsRowLayout = true
    init(task:BubbleTaskSummary,scale:CGFloat) {
        self.task = task; self.scale = scale
        name.stringValue = task.title.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        name.font = .systemFont(ofSize:12*scale); name.lineBreakMode = .byTruncatingTail; name.maximumNumberOfLines = 1
        spinner.font = .monospacedSystemFont(ofSize:12*scale,weight:.medium)
        elapsed.font = .monospacedDigitSystemFont(ofSize:11*scale,weight:.medium); elapsed.alignment = .right
        watch.image = NSImage(systemSymbolName:"stopwatch",accessibilityDescription:L10n.text(.tasks,"overview.accessibilityDescription"))
        activity.stringValue = task.activityLine ?? ""; activity.font = .systemFont(ofSize:11*scale); activity.textColor = StatusTextColor.secondary
        activity.isHidden = task.activityLine == nil
        jump.image = NSImage(systemSymbolName:"arrow.up.right",accessibilityDescription:L10n.text(.tasks,"overview.accessibilityDescription.2"))
        jump.contentTintColor = .tertiaryLabelColor
        update(task)
    }
    func update(_ task:BubbleTaskSummary) {
        if self.task.title != task.title || self.task.active != task.active {titleEffectStart = ProcessInfo.processInfo.systemUptime}
        let workspaceChanged = self.task.directory != task.directory || self.task.fileEdits != task.fileEdits || self.task.active != task.active
        if self.task.directory != task.directory {hasGit = false}
        self.task = task
        if workspaceChanged {updateWorkspace()}
        name.stringValue = task.title.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        activity.stringValue = task.activityLine ?? ""; activity.isHidden = task.activityLine == nil
        activityIcon.isHidden = activity.isHidden
        activityIcon.update(task.activity,pointSize:15*scale)
        let symbol = task.connectionFailed ? "wifi.slash" : task.status == "completed" ? "checkmark.circle.fill" : task.status == "failed" ? "exclamationmark.triangle.fill" : "xmark.circle.fill"
        stateIcon.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        marker.setHoverHelp([name.stringValue,task.activity?.text].compactMap {$0}.joined(separator:"\n")) { [weak self] in
            guard let self else {return false}
            return self.name.hasTruncatedText || self.activity.textOverflows
        }
        let state = task.active ? L10n.text(.tasks,"overview.state") : task.status == "completed" ? L10n.text(.tasks,"overview.state.2") : task.status == "failed" ? L10n.text(.tasks,"overview.state.3") : ["cancelled","canceled"].contains(task.status) ? L10n.text(.tasks,"overview.state.4") : L10n.text(.tasks,"overview.state.5")
        marker.setAccessibilityLabel(name.stringValue+"，"+(task.activityLine ?? state)+L10n.text(.tasks,"overview.update.text"))
        renderedSweep = Int.min; renderedFrame = -1; needsRowLayout = true
    }
    func recordActivity(in monitor:TerminalMonitor) {
        let label = activity.isHidden ? L10n.text(.tasks,"bubble.label.text") : task.activity?.monitorLabel ?? L10n.text(.tasks,"bubble.label.text")
        guard monitoredActivity != label else {return}
        let change = monitoredActivity.map {$0+" → "+label} ?? label
        monitor.write(.bubble,L10n.text(.tasks,"desktopSync.phase.text.2")+TerminalMonitor.tag(task.turnID ?? task.key)+L10n.text(.tasks,"bubbleTaskList.change.text")+change)
        monitoredActivity = label
    }
    func setMetadataVisible(_ visible:Bool) {
        guard visible != (metadata != nil) else {return}
        if visible {
            let bar = WorkspaceStatusView(frame:.zero)
            bar.configure(compact:true,fontSize:11*scale)
            bar.onStatusChange = { [weak self,weak bar] in
                guard let self,let bar,self.metadata === bar,let present = bar.knownGitPresence else {return}
                self.hasGit = present
                if self.renderedMetadataHeight != self.metadataHeight {self.needsRowLayout = true; self.onMetadataResize()}
            }
            metadata = bar; updateWorkspace(); onMetadataResize()
        } else {
            metadata?.deactivate(); metadata = nil; onMetadataResize()
        }
    }
    private func updateWorkspace() {
        metadata?.update(directory:task.directory,context:task.key,turn:task.turnID,edits:task.fileEdits,executing:task.active,visible:true)
    }
    func presentation(width: CGFloat) -> some View {
        let inset = 22 * scale
        metadata?.fitOverview(to: max(1,width-inset))
        renderedMetadataHeight = metadataHeight
        return VStack(alignment: .leading, spacing: 0) {
            Button { [weak self] in CodexConnection.openConversation(self?.task.threadID) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4 * scale) {
                        Group {
                            if task.active && task.activity?.kind != .attention { NativeControl(view: spinner) }
                            else if !task.active { NativeControl(view: stateIcon) }
                            else { Color.clear }
                        }.frame(width: 18 * scale)
                        FlexibleNativeControl(view: name).frame(maxWidth: .infinity)
                        if task.active || task.end != nil {
                            NativeControl(view: watch).frame(width: 13 * scale, height: 13 * scale)
                            NativeControl(view: elapsed).fixedSize()
                        }
                        NativeControl(view: jump).frame(width: 11 * scale, height: 11 * scale)
                    }.frame(height: titleHeight)
                    if task.activityLine != nil {
                        HStack(spacing: 6 * scale) {
                            NativeControl(view: activityIcon).frame(width: activityIcon.layoutSize.width, height: activityIcon.layoutSize.height)
                            FlexibleNativeControl(view: activity)
                        }.frame(height: activityHeight).padding(.leading, inset)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(marker.accessibilityLabel() ?? name.stringValue)
            if let metadata, metadataHeight > 0 {
                FlexibleNativeControl(view: metadata).id(ObjectIdentifier(metadata)).frame(height: renderedMetadataHeight).padding(.leading, inset)
            }
        }.background(FlexibleNativeControl(view: marker).allowsHitTesting(false))
    }
    func stopMotion() {setMetadataVisible(false); activity.stop(); TaskActivityAppearance.stop(activityIcon); restoreTitle(); renderedSweep = Int.min; renderedFrame = -1}
    private func restoreTitle() {
        guard renderedSweep != -2 else {return}
        renderedSweep = -2
        name.attributedStringValue = NSAttributedString(string:name.stringValue,attributes:[.font:name.font!,.foregroundColor:NSColor.labelColor])
    }
    func refresh(frame index:Int) {
        if task.active && ProgressTextEffects.enabled && marker.window?.isVisible == true && !marker.visibleRect.isEmpty {
            let elapsedSweep = ProcessInfo.processInfo.systemUptime-titleEffectStart
            let sweep = ProgressTextEffects.sweepTick(elapsed:elapsedSweep)
            if sweep != renderedSweep {
                renderedSweep = sweep
                name.attributedStringValue = ProgressTextEffects.title(name.stringValue,font:name.font!,appearance:marker.effectiveAppearance,elapsed:elapsedSweep)
            }
        } else {restoreTitle()}
        let waiting = task.activity?.kind == .attention
        spinner.isHidden = !task.active || waiting; stateIcon.isHidden = task.active
        if task.active && renderedFrame != index {
            renderedFrame = index
            spinner.attributedStringValue = InlineStatusLayout.braille(["⠋","⠙","⠹","⠸","⠼","⠴","⠦","⠧","⠇","⠏"][index],font:spinner.font!,color:AppAccent.foregroundColor)
            spinner.textColor = AppAccent.foregroundColor
        }
        let hasTime = task.active || task.end != nil
        elapsed.isHidden = !hasTime; watch.isHidden = !hasTime
        let nextElapsed = task.end.map {TaskTiming.elapsed(start:task.start,end:$0)} ?? (task.active ? TaskTiming.elapsed(start:task.start) : "")
        if elapsed.stringValue != nextElapsed {
            elapsed.stringValue = nextElapsed
            needsRowLayout = true
        }
        guard needsRowLayout else {return}
        needsRowLayout = false
        let textColor = task.active ? NSColor.labelColor : task.connectionFailed ? StatusTextColor.red : task.status == "completed" ? StatusTextColor.green : task.status == "failed" ? StatusTextColor.yellow : StatusTextColor.red
        elapsed.textColor = textColor; watch.contentTintColor = textColor; stateIcon.contentTintColor = textColor
        TaskActivityAppearance.apply(task.activity,icon:activityIcon,text:activity,visible:marker.window?.isVisible == true && !marker.visibleRect.isEmpty)
        if task.activityLine != nil { activity.start() }
    }
}
