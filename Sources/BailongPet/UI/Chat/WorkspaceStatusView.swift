import SwiftUI

@objc protocol WorkspaceStatusSettingsAction {
    func showWorkspaceStatusSettings(_ sender:Any?)
}

// 一条共用的次级信息行：目录入口、Git 摘要、本轮修改。可见入口与倒计时收起的独立小窗按事件更新。
final class WorkspaceStatusView:NSView,NSPopoverDelegate {
    static let compactButtonHeight:CGFloat = 20
    private let directory = WorkspaceLinkButton()
    private let git = HoverIconButton(symbol:"arrow.triangle.branch",label:L10n.text(.workspace,"status.git")), changes = HoverIconButton(symbol:"doc",label:L10n.text(.workspace,"status.git.2"))
    private let popover = AnchoredPopover()
    private let popoverDismissal = PopoverDismissal()
    private var showsChanges = false, fileEdits = [FileEditSummary]()
    private var path = "", conversationKey:String?, taskKey:String?, wasExecuting = false
    private var editSignature = [String]()
    private var monitor:GitWorkspaceMonitor?
    private var stashRequest:GitWorkspaceRequest?, stashFailure:String?
    private var stashes = [GitWorkspaceStatus.Stash]()
    private var spaceStatuses:[HuggingFaceSpace:HuggingFaceSpace.Result] {monitor?.spaceStatuses ?? [:]}
    private var selectedRoot:String?, stashRoot:String?
    private var repositories:[GitRepositoryState] {monitor?.repositories ?? []}
    private var repository:GitRepositoryState? {repositories.first {$0.root == selectedRoot} ?? repositories.first}
    private var snapshot:GitWorkspaceStatus? {repository?.status}
    private var failure:String? {monitor?.failure ?? repository?.failure}
    private var overviewWidth:CGFloat?
    private var wrapsChanges: Bool {
        guard let width = overviewWidth, !git.isHidden, !changes.isHidden else { return false }
        return ceil(git.intrinsicContentSize.width) + spacing + ceil(changes.intrinsicContentSize.width) > width
    }
    private var compact = false
    var spacing: CGFloat = 10 { didSet { if spacing != oldValue { invalidateBarLayout() } } }
    private var barHeight: CGFloat { compact ? Self.compactButtonHeight * (git.font?.pointSize ?? 11)/11 : 24 }
    override var intrinsicContentSize: NSSize {
        let widths = [directory, git, changes].filter { !$0.isHidden }.map { button in
            ceil(button.intrinsicContentSize.width)
        }
        if wrapsChanges { return NSSize(width: widths.max() ?? 0, height: 2 * barHeight) }
        return NSSize(width: widths.reduce(0,+) + CGFloat(max(0,widths.count - 1))*spacing, height: barHeight)
    }
    override var fittingSize: NSSize { intrinsicContentSize }
    private func invalidateBarLayout() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
    override func layout() {
        super.layout()
        if wrapsChanges {
            git.frame = NSRect(x:0, y:barHeight, width:min(bounds.width,ceil(git.intrinsicContentSize.width)), height:barHeight)
            changes.frame = NSRect(x:0, y:0, width:min(bounds.width,ceil(changes.intrinsicContentSize.width)), height:barHeight)
            return
        }
        let visible = [directory, git, changes].filter { !$0.isHidden }
        let gaps = CGFloat(max(0, visible.count - 1)) * spacing
        var available = max(0, bounds.width - gaps)
        func allocate(_ button: NSButton) -> CGFloat {
            guard !button.isHidden else { return 0 }
            let width = min(ceil(button.intrinsicContentSize.width), available)
            available -= width
            return width
        }
        // 右侧文件统计和 Git 状态优先，长目录名使用余下的行宽。
        let changeWidth = allocate(changes)
        let directoryMinimum = directory.isHidden ? 0 : min(available / 3, 60, directory.intrinsicContentSize.width)
        available -= directoryMinimum
        let gitWidth = allocate(git)
        available += directoryMinimum
        let directoryWidth = allocate(directory)
        func place(_ button: NSButton, x: CGFloat, width: CGFloat) {
            button.frame = NSRect(x: x, y: bounds.midY - barHeight / 2, width: width, height: barHeight)
        }
        place(directory, x: bounds.minX, width: directoryWidth)
        place(git, x: bounds.minX + (directory.isHidden ? 0 : directoryWidth + spacing), width: gitWidth)
        place(changes, x: bounds.maxX - changeWidth, width: changeWidth)
    }
    private var active = false, windowObserver:NSObjectProtocol?
    var onContentChange:() -> Void = {}
    var onOpen:(URL) -> Void = {_ in}
    var onStatusChange:() -> Void = {}
    var hasStatus:Bool {snapshot != nil || failure != nil || !changes.isHidden}
    var knownGitPresence:Bool? {
        if let monitor,monitor.loading && !monitor.hasBaseline && failure == nil {return nil}
        return snapshot != nil || failure != nil
    }
    func configure(compact:Bool,fontSize:CGFloat,monochromeDirectory:Bool = false) {
        self.compact = compact
        spacing = compact ? 6 : 10
        directory.emphasizesLink = !compact
        directory.usesMonochromeLink = monochromeDirectory
        directory.font = .systemFont(ofSize:fontSize)
        updateDirectory()
        defer { invalidateBarLayout() }
        for button in [git,changes] {button.horizontalPadding = compact ? 2 : 6}
        let font = NSFont.monospacedSystemFont(ofSize:fontSize,weight:.semibold)
        for button in [git,changes] where button.font != font {
            button.font = font
            let text = NSMutableAttributedString(attributedString:button.attributedTitle)
            text.addAttribute(.font,value:font,range:NSRange(location:0,length:text.length))
            button.attributedTitle = text
        }
        changes.image = NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:fontSize,weight:.semibold))
        git.image = sourceIcon(snapshot?.repositoryKind ?? .generic)
    }
    private func sourceIcon(_ kind:GitWorkspaceStatus.RepositoryKind) -> NSImage {
        let original = GitIcons.repository(kind)
        guard compact,let font = git.font else {return original}
        let image = original.copy() as! NSImage
        let side = font.pointSize
        let factor = side/max(original.size.width,original.size.height)
        image.size = NSSize(width:original.size.width*factor,height:original.size.height*factor)
        let capCenter = InlineStatusLayout.lineBaseline(font:font,height:side)+font.capHeight/2
        image.alignmentRect = NSRect(origin:NSPoint(x:0,y:capCenter-side/2),size:image.size)
        return image
    }
    var hasPresentedDetails:Bool {popover.isShown || git.isHighlighted || changes.isHighlighted || directory.isHighlighted}
    override init(frame:NSRect) {
        super.init(frame:frame)
        [directory, git, changes].forEach { addSubview($0) }
        directory.font = .systemFont(ofSize:11); directory.onOpen = { [weak self] in self?.onOpen($0) }
        directory.setContentHuggingPriority(.defaultLow,for:.horizontal)
        directory.setContentCompressionResistancePriority(.init(249),for:.horizontal)
        for button in [git,changes] {
            button.hoverCornerRadius = 6; button.horizontalPadding = 6; button.bezelStyle = .inline
            button.hoverHelp = nil
            button.imageHugsTitle = true
            button.font = .monospacedSystemFont(ofSize:11,weight:.semibold)
        }
        git.imagePosition = .imageLeading; git.imageScaling = .scaleProportionallyDown
        git.alignment = .left
        git.target = self; git.action = #selector(openDetails); git.setAccessibilityLabel(L10n.text(.workspace,"status.text"))
        (git.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingHead
        git.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        changes.image = NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:11,weight:.semibold))
        changes.imagePosition = .imageLeading; changes.imageScaling = .scaleProportionallyDown
        changes.target = self; changes.action = #selector(openChanges)
        changes.setContentCompressionResistancePriority(.required,for:.horizontal)
        changes.setAccessibilityLabel(L10n.text(.workspace,"status.text.2"))
        git.isHidden = true; changes.isHidden = true; popover.delegate = self
        invalidateBarLayout()
    }
    required init?(coder:NSCoder) {fatalError()}
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver {NotificationCenter.default.removeObserver(windowObserver)}
        NotificationCenter.default.removeObserver(self,name:PetPreferences.didChange,object:PetPreferences.shared)
        if window != nil {
            NotificationCenter.default.addObserver(self,selector:#selector(statusStyleChanged(_:)),name:PetPreferences.didChange,object:PetPreferences.shared)
            updateStatusStyle()
        }
        windowObserver = window.map {window in
            NotificationCenter.default.addObserver(forName:NSWindow.didBecomeKeyNotification,object:window,queue:.main) { [weak self] _ in
                guard let self,self.active,!self.popover.isShown else {return}; self.monitor?.scheduleRefresh()
            }
        }
    }
    @objc private func statusStyleChanged(_ note:Notification) {
        guard let keys = note.userInfo?["keys"] as? [String],keys.contains(where:{$0 == GitStatusStyle.key || $0 == GitTerminology.key}) else {return}
        updateStatusStyle()
    }
    private func updateStatusStyle() {
        guard active,!repositories.isEmpty else {return}
        if popover.isShown {
            if !showsChanges {presentPopoverContent()}
        } else {
            presentStatus(); invalidateBarLayout(); onStatusChange()
        }
    }
    func update(conversation:Conversation?,executing:Bool,visible:Bool,turnKey:String? = nil,turnStart:Date? = nil) {
        guard visible else {if active {deactivate()}; return}
        let turn = turnKey == nil && turnStart == nil ? conversation?.turns.max(by:{$0.date < $1.date}) : conversation?.turns.first {((turnKey != nil && ($0.key == turnKey || $0.id == turnKey)) || (turnStart != nil && $0.date == turnStart))}
        update(directory:conversation?.cwd ?? "",context:conversation?.key,turn:turn?.key,edits:turn?.fileEdits ?? [],executing:executing,visible:visible)
    }
    func update(directory nextPath:String,context:String?,turn:String?,edits:[FileEditSummary],executing:Bool,visible:Bool) {
        let changed = conversationKey != context || path != nextPath
        if path != nextPath {detachMonitor(); selectedRoot = nil; git.isHidden = true}
        if changed {popover.close(); closeDiff(); editSignature = []; taskKey = nil}
        conversationKey = context; path = nextPath
        guard visible else {
            if active {deactivate()}
            return
        }
        let becameActive = !active
        active = true
        if !popover.isShown && (changed || becameActive) {updateDirectory()}
        let signature = edits.flatMap(\.signature)
        let changedEdits = signature != editSignature || taskKey != turn
        let notifyEdits = !changed && !becameActive && changedEdits && (signature != editSignature)
        editSignature = signature; taskKey = turn
        if changed || changedEdits || becameActive {
            updateChanges(edits)
            if popover.isShown && showsChanges {presentPopoverContent()}
        }
        let ended = wasExecuting && !executing; wasExecuting = executing
        if monitor == nil,!path.isEmpty {
            let feed = GitWorkspaceMonitor.directory(path); monitor = feed
            feed.attach(self,spaceChanged:{ [weak self] in self?.updateStatusStyle() }) { [weak self,weak feed] changed,meaningful in
                guard let self,let feed,self.monitor === feed else {return}
                self.gitDidChange(changed:changed,meaningful:meaningful)
            }
            gitDidChange(changed:true,meaningful:false)
        } else if ended {refreshGit()}
        else if changedEdits {monitor?.scheduleRefresh()}
        if changed || changedEdits || becameActive {notifyLayoutChange()}
        if notifyEdits {onContentChange()}
    }
    private func notifyLayoutChange() {if !popover.isShown {onStatusChange()}}
    func deactivate() {
        active = false; detachMonitor(); fileEdits = []; git.isHidden = true; changes.isHidden = true; popover.close(); closeDiff(); invalidateBarLayout()
    }
    private func closeDiff() {WorkspaceDiffPopover.close(anchoredTo:git); WorkspaceDiffPopover.close(anchoredTo:changes)}
    private func detachMonitor() {monitor?.detach(self); monitor = nil; git.hoverHelp = nil}
    deinit {detachMonitor(); if let windowObserver {NotificationCenter.default.removeObserver(windowObserver)}}
    private func updateDirectory() {
        directory.isHidden = compact
        let name = URL(fileURLWithPath:path).lastPathComponent
        let project = snapshot.flatMap {path.hasPrefix($0.root+"/") ? URL(fileURLWithPath:$0.root).lastPathComponent : nil}
        directory.update(path:path,displayName:project.flatMap {$0 == name ? nil : $0+" / "+name} ?? name)
    }
    private func updateChanges(_ edits:[FileEditSummary]) {
        fileEdits = edits
        guard !popover.isShown else {return}
        changes.isHidden = edits.isEmpty
        let known = edits.compactMap(\.lines)
        let added = known.reduce(0) {$0+$1.added}, removed = known.reduce(0) {$0+$1.removed}
        let text = NSMutableAttributedString(string:"\(edits.count)",attributes:[.font:changes.font!,.foregroundColor:StatusTextColor.secondary])
        if !known.isEmpty {
            text.append(NSAttributedString(string:" "))
            text.append(FileEditRendering.counts(.init(added:added,removed:removed),font:changes.font!))
            if known.count < edits.count {text.append(NSAttributedString(string:L10n.text(.workspace,"status.updateChanges.text"),attributes:[.foregroundColor:StatusTextColor.secondary]))}
        }
        text.addAttribute(.font,value:changes.font!,range:NSRange(location:0,length:text.length))
        if changes.attributedTitle != text { changes.attributedTitle = text }
        invalidateBarLayout()
        let description = L10n.format(.workspace,"status.description",String(describing:edits.count))+(known.isEmpty ? "" : L10n.format(.workspace,"status.description.2",String(describing:added),String(describing:removed)))+(known.count < edits.count ? L10n.format(.workspace,"status.description.3",String(describing:edits.count-known.count)) : "")
        changes.setAccessibilityValue(description)
    }
    func fitOverview(to width:CGFloat) {
        guard overviewWidth != width else {return}
        overviewWidth = width
        invalidateBarLayout()
    }
    func refreshGit() {monitor?.refresh()}
    private func gitDidChange(changed:Bool,meaningful:Bool) {
        guard let monitor else {return}
        (popover.contentViewController as? GitWorkspaceDetails)?.setLoading(monitor.loading)
        if monitor.loading && !monitor.hasBaseline && failure == nil && !popover.isShown {
            git.isHidden = false; git.image = sourceIcon(.generic); git.title = L10n.text(.workspace,"status.gitDidChange.title"); git.contentTintColor = .secondaryLabelColor
        } else if popover.isShown {
            if !showsChanges {
                if !monitor.loading {refreshStashes()}
                if changed {presentPopoverContent()}
            }
        } else if changed {
            presentStatus(); updateDirectory()
        }
        if !popover.isShown && (changed || !monitor.hasBaseline) {
            invalidateBarLayout(); onStatusChange()
        }
        if meaningful {onContentChange()}
    }
    private func presentStatus() {
        if repositories.count > 1,monitor?.failure == nil {
            let terms = PetPreferences.shared.gitTerminology
            let summary = repositories.map {$0.summary(using:terms)}.joined(separator:"\n")
            git.isHidden = false; git.image = sourceIcon(.generic)
            var labels = [terms.format("gitWorkspace.repositories",String(repositories.count))]
            let dirty = repositories.filter {$0.status?.clean == false}.count
            let failed = repositories.filter {$0.failure != nil}.count
            if dirty > 0 {labels.append(terms.format("gitWorkspace.dirtyRepositories",String(dirty)))}
            if failed > 0 {labels.append(terms.format("gitWorkspace.failedRepositories",String(failed)))}
            if dirty == 0 && failed == 0 {labels.append(terms.text("gitStatusText.clean"))}
            git.title = labels.joined(separator:" · ")
            git.contentTintColor = .secondaryLabelColor
            git.hoverHelp = summary
            git.setAccessibilityValue(summary)
            return
        }
        git.isHidden = snapshot == nil && failure == nil
        if failure != nil || snapshot == nil {
            git.hoverHelp = nil
            git.image = sourceIcon(.generic); git.title = L10n.text(.workspace,"status.presentStatus.title"); git.contentTintColor = StatusTextColor.orange
            git.setAccessibilityValue(failure ?? L10n.text(.workspace,"status.presentStatus.text")); return
        }
        guard let snapshot else {return}
        git.image = sourceIcon(snapshot.repositoryKind)
        let font = git.font!
        let preferences = PetPreferences.shared
        let style = preferences.gitStatusStyle, terms = preferences.gitTerminology
        let childName = path != snapshot.root && snapshot.root.hasPrefix(path+"/") ? (repository?.name ?? "")+" · " : ""
        let heading = childName+snapshot.title+(snapshot.initial ? terms.text("status.heading") : "")
        func statusHeading(font:NSFont,color:NSColor) -> NSMutableAttributedString {
            let text = NSMutableAttributedString(string:heading,attributes:[.font:font,.foregroundColor:color])
            if let operation = snapshot.operation {
                text.append(NSAttributedString(string:" "+operation.compactTitle,attributes:[.font:font,.foregroundColor:StatusTextColor.red]))
            }
            return text
        }
        let helpFont = NSFont.systemFont(ofSize:11)
        let help = statusHeading(font:helpFont,color:.labelColor)
        let space = snapshot.pushSpace ?? snapshot.remoteSpace
        let spaceStatus = space.flatMap {spaceStatuses[$0]}
        if space != nil {
            let attributes:[NSAttributedString.Key:Any] = [.font:helpFont,.foregroundColor:NSColor.labelColor]
            help.append(NSAttributedString(string:"\n"+L10n.text(.workspace,"spaceStatus.title")+" · ",attributes:attributes))
            help.append(GitStatusText.spaceDetail(spaceStatus,font:helpFont))
        }
        git.setHoverHelp(help) { [weak self] in
            guard let self,!self.popover.isShown else {return false}
            return self.git.imagePosition == .imageOnly || self.git.hasTruncatedTitle(in:self.git.contentBounds)
        }
        let text = statusHeading(font:font,color:.secondaryLabelColor)
        text.append(NSAttributedString(string:"  "))
        text.append(GitStatusText.compact(snapshot,font:font,style:style))
        if let badge = GitStatusText.spaceBadge(spaceStatus,font:font) {
            text.append(NSAttributedString(string:" "))
            text.append(badge)
        }
        text.addAttribute(.font,value:font,range:NSRange(location:0,length:text.length))
        if git.attributedTitle != text {git.attributedTitle = text}
        git.contentTintColor = .secondaryLabelColor
        let tracking = GitStatusText.tracking(snapshot,font:font,terms:terms).string
        let repository = snapshot.repositoryKind == .generic ? nil : snapshot.repositoryKind.title(using:terms)
        let push = snapshot.pushTarget.map {terms.format("status.pushAccessibility",GitStatusText.pushTitle(terms),GitStatusText.push($0,font:font,terms:terms).string)}
        let spaceSummary = space.map {_ in L10n.text(.workspace,"spaceStatus.title")+" "+GitStatusText.spaceStatusTitle(spaceStatus)}
        let accessibility = [repository,heading,snapshot.detachedSummary(using:terms),snapshot.operation?.detailTitle(using:terms),
            snapshot.summary(using:terms),terms.text("status.accessibility")+tracking,push,spaceSummary]
        git.setAccessibilityValue(accessibility.compactMap {$0}.joined(separator:"，"))
    }
    @objc private func openDetails() {
        openPopover(changes:false,anchor:git)
    }
    @objc private func openChanges() {openPopover(changes:true,anchor:changes)}
    private func openPopover(changes:Bool,anchor:NSView) {
        if popover.isShown && showsChanges == changes {popover.performClose(nil); return}
        popover.close(); showsChanges = changes
        popover.behavior = .transient; popover.animates = DisclosureMotion.enabled
        if !changes {refreshStashes()}
        presentPopoverContent()
        popover.show(relativeTo:anchor.bounds,of:anchor,preferredEdge:.maxY)
        popoverDismissal.start(for:popover,anchor:anchor)
    }
    private func presentPopoverContent() {
        let previous = popover.contentViewController as? GitWorkspaceDetails
        let content:NSViewController
        if showsChanges {
            let details = TurnFileEditsDetails(edits:fileEdits,directory:path)
            details.onDiff = { [weak self] target in
                guard let self else {return}
                openDiff(target,from:changes)
            }
            content = details
        } else {content = makeDetails()}
        _ = content.view
        // 已打开时只因真实内容变化替换一次，避免加载态与完成态两次尺寸动画。
        let animated = popover.animates
        if popover.isShown {popover.animates = false}
        popover.contentViewController = content; popover.contentSize = content.preferredContentSize
        popover.animates = animated
        if let previous,let updated = content as? GitWorkspaceDetails {updated.restoreReadingPosition(from:previous)}
    }
    private func makeDetails() -> GitWorkspaceDetails {
        let loading = monitor?.loading == true || stashRequest != nil
        let preferences = PetPreferences.shared
        let content = GitWorkspaceDetails(directory:path,repositories:repositories,repository:repository,stashes:stashes,stashLoading:stashRequest != nil && stashes.isEmpty,
            failure:failure ?? monitor?.observationFailure ?? stashFailure,loading:loading,style:preferences.gitStatusStyle,
            terms:preferences.gitTerminology,spaceStatuses:spaceStatuses)
        content.onSelectRepository = { [weak self] root in
            guard let self,self.repository?.root != root else {return}
            self.selectedRoot = root
            self.refreshStashes()
            self.presentPopoverContent()
        }
        content.onRetry = { [weak self] in self?.refreshGit() }
        content.onDiff = { [weak self] target in
            guard let self else {return}
            openDiff(target,from:git)
        }
        return content
    }
    private func openDiff(_ target:WorkspaceDiffTarget,from anchor:NSView) {
        popover.close()
        target.open(from:anchor,rect:anchor.bounds)
    }
    private func refreshStashes() {
        stashRequest?.cancel(); stashRequest = nil
        if stashRoot != snapshot?.root {stashes = []; stashFailure = nil; stashRoot = snapshot?.root}
        guard let snapshot,snapshot.stashes > 0 else {stashes = []; stashFailure = nil; return}
        let query = GitWorkspaceRequest(); stashRequest = query
        query.startStashes(directory:snapshot.root,previous:stashes) { [weak self,weak query] result in
            guard let self,let query,self.stashRequest === query else {return}
            self.stashRequest = nil
            guard self.popover.isShown,!self.showsChanges else {return}
            let oldStashes = self.stashes, oldFailure = self.stashFailure
            switch result {
            case .success(let stashes):self.stashes = stashes; self.stashFailure = nil
            case .failure(let error):self.stashFailure = error.localizedDescription
            }
            if oldStashes != self.stashes || oldFailure != self.stashFailure || oldStashes.isEmpty {self.presentPopoverContent()}
            else {(self.popover.contentViewController as? GitWorkspaceDetails)?.setLoading(self.monitor?.loading == true)}
        }
    }
    func popoverDidClose(_ notification:Notification) {
        popoverDismissal.stop(); popover.contentViewController = nil
        stashRequest?.cancel(); stashRequest = nil; stashes = []; stashFailure = nil
        guard active else {return}
        presentStatus(); updateDirectory(); updateChanges(fileEdits); onStatusChange()
    }
    func containsInteraction(at point:NSPoint) -> Bool {
        (popover.isShown && popover.contentViewController?.view.window?.frame.contains(point) == true)
            || WorkspaceDiffPopover.contains(point,anchoredTo:git) || WorkspaceDiffPopover.contains(point,anchoredTo:changes)
    }
}

private final class GitWorkspaceDetails:NSViewController,NSTableViewDataSource,NSTableViewDelegate {
    private static let contentWidth: CGFloat = 420
    private static let stashLeading: CGFloat = 28
    private static let stashTrailing: CGFloat = 6
    private static let stashNameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let stashNoteFont = NSFont.systemFont(ofSize: 11)

    private enum Row {
        case operation(String), heading(GitWorkspaceStatus.Group,Int), file(GitWorkspaceStatus.Entry)
        case stashHeading(String), stashSubject(String), stashLoading, stashFile(path:String,commit:String)
        var file:FileIdentity? {
            switch self {
            case .file(let entry):return .init(path:entry.path,group:entry.group,stashCommit:nil)
            case .stashFile(let path,let commit):return .init(path:path,group:nil,stashCommit:commit)
            case .operation,.heading,.stashHeading,.stashSubject,.stashLoading:return nil
            }
        }
    }
    private struct FileIdentity:Equatable {let path:String, group:GitWorkspaceStatus.Group?, stashCommit:String?}
    private let directory:String, repositories:[GitRepositoryState], repository:GitRepositoryState?, failure:String?
    private var snapshot:GitWorkspaceStatus? {repository?.status}
    var onSelectRepository:(String) -> Void = {_ in}
    private let style:GitStatusStyle
    private let terms:GitTerminology
    private let spaceStatuses:[HuggingFaceSpace:HuggingFaceSpace.Result]
    private var loading:Bool
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var fileScroll: NSScrollView?
    private var diffButton: NSButton?
    func setLoading(_ loading: Bool) {
        guard self.loading != loading else { return }
        self.loading = loading
        if isViewLoaded { render() }
    }
    private var rows = [Row]()
    private let table = WorkspaceFileTable()
    private var stashTextWidth: CGFloat {
        let scrollbar = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return Self.contentWidth - Self.stashLeading - Self.stashTrailing - scrollbar
    }
    var onRetry:() -> Void = {}
    var onDiff:(WorkspaceDiffTarget) -> Void = {_ in}
    func restoreReadingPosition(from previous:GitWorkspaceDetails) {
        guard repository?.root == previous.repository?.root else {return}
        view.layoutSubtreeIfNeeded()
        if let origin = previous.table.enclosingScrollView?.contentView.bounds.origin,let scroll = table.enclosingScrollView {
            scroll.contentView.scroll(to:origin); scroll.reflectScrolledClipView(scroll.contentView)
        }
        let selected = previous.table.selectedRowIndexes.compactMap {index in
            previous.rows.indices.contains(index) ? previous.rows[index].file : nil
        }
        let indices = rows.indices.filter {index in
            rows[index].file.map {selected.contains($0)} ?? false
        }
        table.selectRowIndexes(IndexSet(indices),byExtendingSelection:false)
    }
    init(directory:String,repositories:[GitRepositoryState],repository:GitRepositoryState?,stashes:[GitWorkspaceStatus.Stash],stashLoading:Bool,failure:String?,loading:Bool,
         style:GitStatusStyle,terms:GitTerminology,spaceStatuses:[HuggingFaceSpace:HuggingFaceSpace.Result]) {
        self.directory = directory; self.repositories = repositories; self.repository = repository; self.failure = failure; self.loading = loading
        self.style = style; self.terms = terms; self.spaceStatuses = spaceStatuses
        super.init(nibName:nil,bundle:nil)
        if let snapshot {
            if let operation = snapshot.operation {rows.append(.operation(operation.detailTitle(using:terms)))}
            for group in GitWorkspaceStatus.Group.allCases {
                let entries = snapshot.entries.filter {$0.group == group}
                if !entries.isEmpty {rows.append(.heading(group,entries.count)); rows += entries.map(Row.file)}
            }
        }
        for (index,stash) in stashes.enumerated() {
            let reference = "stash@{\(index)}"
            let titleKey = terms == .english && stash.paths.count == 1 ? "status.stashFileTitle" : "status.stashFilesTitle"
            rows.append(.stashHeading(terms.format(titleKey,reference,String(stash.paths.count))))
            if !stash.subject.isEmpty {rows.append(.stashSubject(stash.subject))}
            rows += stash.paths.map {.stashFile(path:$0,commit:stash.commit)}
        }
        if stashLoading {rows.append(.stashLoading)}
    }
    required init?(coder:NSCoder) {fatalError()}
    override func loadView() {
        if !rows.isEmpty {
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
            scroll.contentView.drawsBackground = false
            scroll.verticalScrollElasticity = .allowed
            let column = NSTableColumn(identifier:.init("file")); column.resizingMask = .autoresizingMask
            table.addTableColumn(column); table.rowHeight = 26; table.intercellSpacing = .zero
            table.delegate = self; table.dataSource = self
            table.fileURLForRow = { [weak self] row in
                guard let self,rows.indices.contains(row),let file = rows[row].file,let root = snapshot?.root else {return nil}
                return URL(fileURLWithPath:root,isDirectory:true).appendingPathComponent(file.path)
            }
            table.fileGroupForRow = { [weak self] row in
                guard let self,rows.indices.contains(row) else {return nil}
                switch rows[row] {
                case .heading(let group,_):return group
                case .file(let entry):return entry.group
                case .operation,.stashHeading,.stashSubject,.stashLoading,.stashFile:return nil
                }
            }
            table.diffForRow = { [weak self] row in
                guard let self,let snapshot,rows.indices.contains(row),case .file(let entry) = rows[row] else {return nil}
                return .git(directory:directory,snapshot:snapshot,entry:entry)
            }
            table.onDiff = onDiff
            table.setAccessibilityLabel(L10n.text(.workspace,"status.metadata.text.8"))
            scroll.documentView = table; fileScroll = scroll
            if snapshot?.entries.isEmpty == false { diffButton = table.makeDiffButton() }
        }
        view = host
        render()
    }
    private func render() {
        let page = WorkspaceSummaryView(repositories: repositories, selection: repository?.root, snapshot: snapshot,
            failure: failure, loading: loading, style: style, terms: terms, spaceStatuses: spaceStatuses,
            fileScroll: fileScroll, diffButton: diffButton,
            tableHeight: tableHeight,
            select: { [weak self] in self?.onSelectRepository($0) }, retry: { [weak self] in self?.onRetry() })
        host.rootView = AnyView(page.frame(width: Self.contentWidth).padding(16).fixedSize().modifier(PetAccentTint()))
        preferredContentSize = host.fittingSize
        host.setFrameSize(preferredContentSize)
    }
    private var tableHeight: CGFloat {
        var height: CGFloat = 0
        for row in rows.indices {
            height += rowHeight(row)
            if height >= 300 {return 300}
        }
        return height
    }

    private func rowHeight(_ row:Int) -> CGFloat {
        switch rows[row] {
        case .operation,.heading,.stashHeading:return row == 0 ? 22 : 30
        case .stashLoading:return 20
        case .file:return 26
        case .stashSubject(let subject):return stashRowHeight(stashNote(subject), minimum: 20)
        case .stashFile(let path,_):return stashRowHeight(stashPath(path), minimum: 26)
        }
    }

    private func stashRowHeight(_ text: NSAttributedString, minimum: CGFloat) -> CGFloat {
        let bounds = text.boundingRect(with: NSSize(width: stashTextWidth - 4, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(minimum, ceil(bounds.height) + 8)
    }

    private func stashNote(_ value: String) -> NSAttributedString {
        stashText(value, font: Self.stashNoteFont, color: .secondaryLabelColor)
    }

    private func stashPath(_ path: String) -> NSAttributedString {
        let path = path as NSString
        let value = NSMutableAttributedString(attributedString: stashText(path.lastPathComponent, font: Self.stashNameFont, color: .labelColor))
        let parent = path.deletingLastPathComponent
        if !parent.isEmpty {
            let directory = stashNote(parent)
            let gap = stashNote("    ")
            let fitsOnOneLine = value.size().width + gap.size().width + directory.size().width <= stashTextWidth - 4
            value.append(fitsOnOneLine ? gap : stashNote("\n"))
            value.append(directory)
        }
        return value
    }

    private func stashText(_ value: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        return NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    private func wrappedStashRow(_ value: NSAttributedString, accessibility: String, isFile: Bool = false) -> NSView {
        let text = NSTextField(wrappingLabelWithString: "")
        text.attributedStringValue = value
        text.maximumNumberOfLines = 0
        text.lineBreakMode = .byCharWrapping
        text.preferredMaxLayoutWidth = stashTextWidth
        text.setAccessibilityLabel(accessibility)
        let cell = TopDownView()
        cell.addSubview(text); text.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.stashLeading),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Self.stashTrailing),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        if isFile {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: Self.stashNameFont.pointSize, weight: .semibold)
            icon.contentTintColor = .secondaryLabelColor
            cell.addSubview(icon); icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
                icon.centerYAnchor.constraint(equalTo: text.firstBaselineAnchor, constant: -Self.stashNameFont.capHeight / 2)
            ])
            cell.hoverHelp = accessibility
        }
        return cell
    }

    func tableView(_ tableView:NSTableView,heightOfRow row:Int) -> CGFloat {rowHeight(row)}
    func numberOfRows(in tableView:NSTableView) -> Int {rows.count}
    func tableView(_ tableView:NSTableView,rowViewForRow row:Int) -> NSTableRowView? {
        rows[row].file == nil ? nil : WorkspaceFileTableRow()
    }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
        func heading(_ title:NSAttributedString,accessibility:String,subordinate:Bool = false) -> NSView {
            let text = NSTextField(labelWithString:""); text.attributedStringValue = title
            text.lineBreakMode = .byTruncatingTail
            text.setAccessibilityLabel(accessibility)
            if subordinate {text.setHoverHelp(accessibility) { [weak text] in text?.hasTruncatedText == true }}
            let cell = TopDownView(); cell.addSubview(text); text.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:subordinate ? 28 : 4),
                text.trailingAnchor.constraint(lessThanOrEqualTo:cell.trailingAnchor,constant:-6),
                text.centerYAnchor.constraint(equalTo:cell.centerYAnchor)
            ])
            return cell
        }
        func note(_ title:String) -> NSView {
            let text = NSAttributedString(string:title,attributes:[.font:NSFont.systemFont(ofSize:11),.foregroundColor:NSColor.secondaryLabelColor])
            return heading(text,accessibility:title,subordinate:true)
        }
        let font = NSFont.systemFont(ofSize:11,weight:.semibold)
        switch rows[row] {
        case .operation(let title):
            return heading(GitStatusText.operationDetail(title,font:font),accessibility:title)
        case .heading(let group,let count):
            let accessibility = terms.format("status.tableView.text",terms.text(group.titleKey),String(count))
            return heading(GitStatusText.groupDetail(group,count:count,font:font,style:style,terms:terms),accessibility:accessibility)
        case .stashHeading(let title):
            return heading(GitStatusText.stashDetail(title,font:font,style:style),accessibility:title)
        case .stashSubject(let subject):
            return wrappedStashRow(stashNote(subject),accessibility:subject)
        case .stashLoading:
            return note(terms.text("status.stashLoading"))
        case .stashFile(let path,_):
            return wrappedStashRow(stashPath(path),accessibility:path,isFile:true)
        case .file(let entry):
            let (symbol,color) = WorkspaceFileRow.symbol(for:entry)
            let parent = (entry.path as NSString).deletingLastPathComponent
            return WorkspaceFileRow(title:(entry.path as NSString).lastPathComponent,symbol:symbol,color:color,
                detail:entry.originalPath.map {$0+" → "+entry.path} ?? entry.path,directory:parent,change:entry.change.title(using:terms))
        }
    }
    func tableView(_ tableView:NSTableView,shouldSelectRow row:Int) -> Bool {rows[row].file != nil}
}
