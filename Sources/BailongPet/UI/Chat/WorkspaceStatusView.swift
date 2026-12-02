import SwiftUI

@objc protocol WorkspaceStatusSettingsAction {
    func showWorkspaceStatusSettings(_ sender:Any?)
}

private final class WorkspaceBarItem {
    let anchor = NSView()
    var pressed = false
    var isHidden = true
    var image: NSImage?
    var font = NSFont.monospacedSystemFont(ofSize:11,weight:.semibold)
    var ink = NSColor.secondaryLabelColor
    var text = NSAttributedString()
    var counters = NSAttributedString()
    var accessibility = ""
    var horizontalPadding: CGFloat = 6
    var title: String {
        get { text.string }
        set { text = NSAttributedString(string:newValue,attributes:[.font:font]); counters = NSAttributedString() }
    }
    var width: CGFloat {
        ceil(text.size().width) + fixedWidth
    }
    var fixedWidth: CGFloat {
        (image == nil ? 0 : font.pointSize + 4) + horizontalPadding * 2
            + (counters.length == 0 ? 0 : 4 + ceil(counters.size().width))
    }
    func button(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment:.firstTextBaseline,spacing:4) {
                if let image {
                    Image(nsImage:image).renderingMode(.template).resizable().scaledToFit()
                        .frame(width:font.pointSize,height:font.pointSize).alignSymbol(to:font)
                }
                Text(AttributedString(text)).font(Font(font)).lineLimit(1).truncationMode(.middle)
                if counters.length > 0 {
                    Text(AttributedString(counters)).font(Font(font)).fixedSize()
                }
            }.foregroundStyle(Color(nsColor:ink)).padding(.horizontal,horizontalPadding)
        }.buttonStyle(WorkspaceBarButtonStyle(item:self)).accessibilityLabel(label).accessibilityValue(accessibility)
            .background(FlexibleNativeControl(view:anchor).allowsHitTesting(false))
    }
}

private struct WorkspaceDirectoryButton: View {
    let item: WorkspaceBarItem
    let path: String
    let monochrome: Bool
    let action: () -> Void
    @Environment(\.petAccentForeground) private var accentInk

    var body: some View {
        let ink: Color = path.isEmpty ? .secondary : monochrome ? .primary : accentInk
        Button(action: action) {
            Text(item.title).font(Font(item.font)).lineLimit(1).truncationMode(.middle)
        }.buttonStyle(.link).tint(ink).accentColor(ink).foregroundStyle(ink).disabled(path.isEmpty).accessibilityValue(path)
            .background(FlexibleNativeControl(view: item.anchor).allowsHitTesting(false))
    }
}

private struct WorkspaceBarButtonStyle: ButtonStyle {
    let item: WorkspaceBarItem
    @ViewState private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle()).onHover { hovering = $0 }
            .onChange(of: configuration.isPressed) { _, pressed in item.pressed = pressed }
            .onDisappear { item.pressed = false }
    }
}

// 一条共用的次级信息行：目录入口、Git 摘要、本轮修改。可见入口与倒计时收起的独立小窗按事件更新。
final class WorkspaceStatusView:NSView,NSPopoverDelegate {
    static let compactButtonHeight:CGFloat = 20
    private let directory = WorkspaceBarItem(), git = WorkspaceBarItem(), changes = WorkspaceBarItem()
    private let host = NSHostingView(rootView:AnyView(EmptyView()))
    private var monochromeDirectory = false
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
    private var failure:WorkspaceReadFailure? {monitor?.failure ?? repository?.failure}
    private var overviewWidth:CGFloat?
    private var wrapsChanges: Bool {
        guard let width = overviewWidth, !git.isHidden, !changes.isHidden else { return false }
        let minimumGitWidth = min(git.width, git.fixedWidth + git.font.pointSize * 4)
        return minimumGitWidth + spacing + changes.width > width
    }
    private var configured = false
    private var compact = false
    var spacing: CGFloat = 10 { didSet { if spacing != oldValue { invalidateBarLayout() } } }
    private var barHeight: CGFloat { compact ? Self.compactButtonHeight * git.font.pointSize/11 : 24 }
    override var intrinsicContentSize: NSSize {
        let widths = [directory,git,changes].filter { !$0.isHidden }.map(\.width)
        if wrapsChanges { return NSSize(width:widths.max() ?? 0,height:2*barHeight) }
        return NSSize(width:widths.reduce(0,+) + CGFloat(max(0,widths.count-1))*spacing,height:barHeight)
    }
    override var fittingSize: NSSize { intrinsicContentSize }
    private func invalidateBarLayout() {
        let directoryButton = WorkspaceDirectoryButton(item: directory, path: path, monochrome: monochromeDirectory) { [weak self] in
            guard let self,!path.isEmpty else { return }
            onOpen(URL(fileURLWithPath:path,isDirectory:true))
        }
        let availableGitWidth = overviewWidth.map { width in
            let reserved = changes.isHidden || wrapsChanges ? 0 : spacing + changes.width
            return min(git.width, max(0, width - reserved))
        }
        let gitButton = git.button(L10n.text(.workspace,"status.text")) { [weak self] in self?.openDetails() }
            .frame(maxWidth:availableGitWidth,alignment:.leading)
        let changeButton = changes.button(L10n.text(.workspace,"status.text.2")) { [weak self] in self?.openChanges() }
            .fixedSize(horizontal:true,vertical:false)
        let content = Group {
            if wrapsChanges {
                VStack(alignment:.leading,spacing:0) {
                    gitButton.frame(height:barHeight)
                    changeButton.frame(height:barHeight)
                }
            } else {
                HStack(spacing:spacing) {
                    if !directory.isHidden { directoryButton }
                    if !git.isHidden { gitButton.layoutPriority(1) }
                    if !changes.isHidden { changeButton.layoutPriority(2) }
                }.frame(height:barHeight)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
        host.rootView = AnyView(content.modifier(PetTheme()))
        invalidateIntrinsicContentSize()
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
        guard !configured || self.compact != compact || directory.font.pointSize != fontSize ||
                self.monochromeDirectory != monochromeDirectory else { return }
        configured = true
        self.compact = compact
        spacing = compact ? 6 : 10
        self.monochromeDirectory = monochromeDirectory
        directory.font = .systemFont(ofSize:fontSize)
        directory.horizontalPadding = 0
        for item in [git,changes] {
            item.horizontalPadding = compact ? 2 : 6
            item.font = .monospacedSystemFont(ofSize:fontSize,weight:.semibold)
        }
        changes.image = NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)
        git.image = GitIcons.repository(snapshot?.repositoryKind ?? .generic)
        updateDirectory()
        if active { presentStatus(); updateChanges(fileEdits) }
        invalidateBarLayout()
    }
    var hasPresentedDetails:Bool { popover.isShown || git.pressed || changes.pressed }
    override init(frame:NSRect) {
        super.init(frame:frame)
        host.sizingOptions = []; host.frame = bounds; host.autoresizingMask = [.width,.height]
        addSubview(host)
        popover.delegate = self
        configure(compact:false,fontSize:11)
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
    private func closeDiff() {WorkspaceDiffPopover.close(anchoredTo:git.anchor); WorkspaceDiffPopover.close(anchoredTo:changes.anchor)}
    private func detachMonitor() {monitor?.detach(self); monitor = nil; git.anchor.hoverHelp = nil}
    deinit {detachMonitor(); if let windowObserver {NotificationCenter.default.removeObserver(windowObserver)}}
    private func updateDirectory() {
        directory.isHidden = compact
        let name = URL(fileURLWithPath:path).lastPathComponent
        let project = snapshot.flatMap {path.hasPrefix($0.root+"/") ? URL(fileURLWithPath:$0.root).lastPathComponent : nil}
        directory.title = path.isEmpty ? L10n.text(.workspace,"composerControls.update.text") : project.flatMap {$0 == name ? nil : $0+" / "+name} ?? name
        directory.anchor.setHoverHelp(path.isEmpty ? nil : path) { [weak self] in
            guard let self else { return false }
            return directory.width > directory.anchor.bounds.width + 1
        }
    }
    private func updateChanges(_ edits:[FileEditSummary]) {
        fileEdits = edits
        guard !popover.isShown else {return}
        changes.isHidden = edits.isEmpty
        let known = edits.compactMap(\.lines)
        let added = known.reduce(0) {$0+$1.added}, removed = known.reduce(0) {$0+$1.removed}
        let text = NSMutableAttributedString(string:"\(edits.count)",attributes:[.font:changes.font,.foregroundColor:StatusTextColor.secondary])
        if !known.isEmpty {
            text.append(NSAttributedString(string:" "))
            text.append(FileEditRendering.counts(.init(added:added,removed:removed),font:changes.font))
            if known.count < edits.count {text.append(NSAttributedString(string:L10n.text(.workspace,"status.updateChanges.text"),attributes:[.foregroundColor:StatusTextColor.secondary]))}
        }
        text.addAttribute(.font,value:changes.font,range:NSRange(location:0,length:text.length))
        if changes.text != text { changes.text = text }
        let description = L10n.format(.workspace,"status.description",String(describing:edits.count))+(known.isEmpty ? "" : L10n.format(.workspace,"status.description.2",String(describing:added),String(describing:removed)))+(known.count < edits.count ? L10n.format(.workspace,"status.description.3",String(describing:edits.count-known.count)) : "")
        changes.accessibility = description
        invalidateBarLayout()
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
            git.isHidden = false; git.image = GitIcons.repository(.generic); git.title = L10n.text(.workspace,"status.gitDidChange.title"); git.ink = .secondaryLabelColor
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
            git.isHidden = false; git.image = GitIcons.repository(.generic)
            var labels = [terms.format("gitWorkspace.repositories",String(repositories.count))]
            let dirty = repositories.filter {$0.status?.clean == false}.count
            let failed = repositories.filter {$0.failure != nil}.count
            if dirty > 0 {labels.append(terms.format("gitWorkspace.dirtyRepositories",String(dirty)))}
            if failed > 0 {labels.append(terms.format("gitWorkspace.failedRepositories",String(failed)))}
            if dirty == 0 && failed == 0 {labels.append(terms.text("gitStatusText.clean"))}
            git.title = labels.joined(separator:" · ")
            git.ink = .secondaryLabelColor
            git.anchor.hoverHelp = summary
            git.accessibility = summary
            return
        }
        git.isHidden = snapshot == nil && failure == nil
        if failure != nil || snapshot == nil {
            git.anchor.hoverHelp = failure?.localizedDescription
            git.image = GitIcons.repository(.generic); git.title = L10n.text(.workspace,failure?.permissionMessage == nil ? "status.presentStatus.title" : "workspace.access.short"); git.ink = StatusTextColor.orange
            git.accessibility = failure?.localizedDescription ?? L10n.text(.workspace,"status.presentStatus.text"); return
        }
        guard let snapshot else {return}
        git.image = GitIcons.repository(snapshot.repositoryKind)
        let font = git.font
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
        git.anchor.setHoverHelp(help) { [weak self] in
            guard let self,!self.popover.isShown else {return false}
            return self.git.width > self.git.anchor.bounds.width + 1
        }
        git.text = statusHeading(font:font,color:.secondaryLabelColor)
        let text = NSMutableAttributedString(attributedString:GitStatusText.compact(snapshot,font:font,style:style))
        if let badge = GitStatusText.spaceBadge(spaceStatus,font:font) {
            text.append(NSAttributedString(string:" "))
            text.append(badge)
        }
        text.addAttribute(.font,value:font,range:NSRange(location:0,length:text.length))
        git.counters = text
        git.ink = .secondaryLabelColor
        let tracking = GitStatusText.tracking(snapshot,font:font,terms:terms).string
        let repository = snapshot.repositoryKind == .generic ? nil : snapshot.repositoryKind.title(using:terms)
        let push = snapshot.pushTarget.map {terms.format("status.pushAccessibility",GitStatusText.pushTitle(terms),GitStatusText.push($0,font:font,terms:terms).string)}
        let spaceSummary = space.map {_ in L10n.text(.workspace,"spaceStatus.title")+" "+GitStatusText.spaceStatusTitle(spaceStatus)}
        let accessibility = [repository,heading,snapshot.detachedSummary(using:terms),snapshot.operation?.detailTitle(using:terms),
            snapshot.summary(using:terms),terms.text("status.accessibility")+tracking,push,spaceSummary]
        git.accessibility = accessibility.compactMap {$0}.joined(separator:"，")
    }
    @objc private func openDetails() {
        openPopover(changes:false,anchor:git.anchor)
    }
    @objc private func openChanges() {openPopover(changes:true,anchor:changes.anchor)}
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
                openDiff(target,from:changes.anchor)
            }
            content = details
        } else {content = makeDetails()}
        if let previous, let updated = content as? GitWorkspaceDetails {
            previous.update(from: updated)
            return
        }
        _ = content.view
        // 已打开时只因真实内容变化替换一次，避免加载态与完成态两次尺寸动画。
        let animated = popover.animates
        if popover.isShown {popover.animates = false}
        popover.contentViewController = content; popover.contentSize = content.preferredContentSize
        popover.animates = animated
    }
    private func makeDetails() -> GitWorkspaceDetails {
        let loading = monitor?.loading == true || stashRequest != nil
        let preferences = PetPreferences.shared
        let content = GitWorkspaceDetails(directory:path,repositories:repositories,repository:repository,stashes:stashes,stashLoading:stashRequest != nil && stashes.isEmpty,
            failure:failure?.localizedDescription ?? monitor?.observationFailure ?? stashFailure,needsFolderAccess:failure?.permissionMessage != nil,loading:loading,style:preferences.gitStatusStyle,
            terms:preferences.gitTerminology,spaceStatuses:spaceStatuses)
        content.onResize = { [weak self, weak content] size in
            guard let self, let content, popover.contentViewController === content, popover.contentSize != size else { return }
            popover.contentSize = size
        }
        content.onSelectRepository = { [weak self] root in
            guard let self,self.repository?.root != root else {return}
            self.selectedRoot = root
            self.refreshStashes()
            self.presentPopoverContent()
        }
        content.onRetry = { [weak self] in self?.refreshGit() }
        content.onDiff = { [weak self] target in
            guard let self else {return}
            openDiff(target,from:git.anchor)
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
            || WorkspaceDiffPopover.contains(point,anchoredTo:git.anchor) || WorkspaceDiffPopover.contains(point,anchoredTo:changes.anchor)
    }
}

private final class GitWorkspaceDetails: NSHostingController<AnyView> {
    private static let contentWidth: CGFloat = 420
    private static let stashLeading: CGFloat = 28
    private static let stashTrailing: CGFloat = 6
    private static let stashNameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let stashNoteFont = NSFont.systemFont(ofSize: 11)

    private enum Row {
        case operation(String), heading(GitWorkspaceStatus.Group,Int), file(GitWorkspaceStatus.Entry)
        case stashHeading(String,String), stashSubject(String,String), stashLoading, stashFile(path:String,commit:String)
    }
    private let directory: String
    private var repositories: [GitRepositoryState], repository: GitRepositoryState?, failure: String?
    private var snapshot:GitWorkspaceStatus? {repository?.status}
    var onSelectRepository:(String) -> Void = {_ in}
    private var style:GitStatusStyle
    private var terms:GitTerminology
    private var spaceStatuses:[HuggingFaceSpace:HuggingFaceSpace.Result]
    private var loading:Bool
    private var needsFolderAccess:Bool
    var onResize: (CGSize) -> Void = { _ in }
    override var preferredContentSize: NSSize {
        didSet { if preferredContentSize != oldValue { onResize(preferredContentSize) } }
    }
    func setLoading(_ loading: Bool) {
        guard self.loading != loading else { return }
        self.loading = loading
        if isViewLoaded { render() }
    }
    private var rows = [Row]()
    private var stashTextWidth: CGFloat {
        let scrollbar = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return Self.contentWidth - Self.stashLeading - Self.stashTrailing - scrollbar
    }
    var onRetry:() -> Void = {}
    var onDiff:(WorkspaceDiffTarget) -> Void = {_ in}
    func update(from next: GitWorkspaceDetails) {
        repositories = next.repositories; repository = next.repository; failure = next.failure
        style = next.style; terms = next.terms; spaceStatuses = next.spaceStatuses
        loading = next.loading; needsFolderAccess = next.needsFolderAccess; rows = next.rows
        render()
    }
    init(directory:String,repositories:[GitRepositoryState],repository:GitRepositoryState?,stashes:[GitWorkspaceStatus.Stash],stashLoading:Bool,failure:String?,needsFolderAccess:Bool,loading:Bool,
         style:GitStatusStyle,terms:GitTerminology,spaceStatuses:[HuggingFaceSpace:HuggingFaceSpace.Result]) {
        self.directory = directory; self.repositories = repositories; self.repository = repository; self.failure = failure; self.loading = loading
        self.style = style; self.terms = terms; self.spaceStatuses = spaceStatuses
        self.needsFolderAccess = needsFolderAccess
        super.init(rootView:AnyView(EmptyView()))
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
            rows.append(.stashHeading(stash.commit,terms.format(titleKey,reference,String(stash.paths.count))))
            if !stash.subject.isEmpty {rows.append(.stashSubject(stash.commit,stash.subject))}
            rows += stash.paths.map {.stashFile(path:$0,commit:stash.commit)}
        }
        if stashLoading {rows.append(.stashLoading)}
    }
    @MainActor required dynamic init?(coder:NSCoder) {fatalError()}
    override func viewDidLoad() {
        super.viewDidLoad()
        sizingOptions = [.preferredContentSize]
        render()
    }
    private func render() {
        let page = WorkspaceSummaryView(repositories: repositories, selection: repository?.root, snapshot: snapshot,
            failure: failure, needsFolderAccess: needsFolderAccess, loading: loading, style: style, terms: terms, spaceStatuses: spaceStatuses,
            fileList: rows.isEmpty ? nil : WorkspaceFileList(items:rows.indices.map(item),width:Self.contentWidth,maximumHeight:300,
                title:L10n.text(.workspace,"status.metadata.text.8"),onDiff:onDiff),
            select: { [weak self] in self?.onSelectRepository($0) }, retry: { [weak self] in self?.onRetry() })
        rootView = AnyView(page.frame(width: Self.contentWidth).padding(16)
            .frame(maxHeight:.infinity, alignment:.topLeading).modifier(PetTheme()))
        // Measure the ideal height at the displayed width. AppKit owns the actual popover frame.
        preferredContentSize = view.fittingSize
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
            let fitsOnOneLine = value.size().width + gap.size().width + directory.size().width <= stashTextWidth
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

    private func item(_ index: Int) -> WorkspaceFileItem {
        func text(_ value: NSAttributedString, _ label: String, leading: CGFloat = 4) -> AnyView {
            AnyView(Text(AttributedString(value)).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.leading,leading).padding(.trailing,Self.stashTrailing).accessibilityLabel(label))
        }
        func url(_ path: String) -> URL? { snapshot.map { URL(fileURLWithPath:$0.root,isDirectory:true).appendingPathComponent(path) } }
        let font = NSFont.systemFont(ofSize:11,weight:.semibold)
        switch rows[index] {
        case .operation(let title):
            return .init(id:.operation,content:text(GitStatusText.operationDetail(title,font:font),title))
        case .heading(let group,let count):
            let title = terms.format("status.tableView.text",terms.text(group.titleKey),String(count))
            return .init(id:.group(group),content:text(GitStatusText.groupDetail(group,count:count,font:font,style:style,terms:terms),title),group:group)
        case .stashHeading(let commit,let title):
            return .init(id:.stash(commit),content:text(GitStatusText.stashDetail(title,font:font,style:style),title))
        case .stashSubject(let commit,let subject):
            return .init(id:.subject(commit),content:text(stashNote(subject),subject,leading:Self.stashLeading))
        case .stashLoading:
            let title = terms.text("status.stashLoading")
            return .init(id:.loading,content:text(stashNote(title),title,leading:Self.stashLeading))
        case .stashFile(let path,let commit):
            let row = HStack(alignment:.firstTextBaseline,spacing:8) {
                Image(systemName:"doc").font(Font(Self.stashNameFont)).frame(width:16)
                Text(AttributedString(stashPath(path))).frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.leading,4).padding(.trailing,Self.stashTrailing).help(path)
            return .init(id:.file(path,nil,commit),content:AnyView(row),url:url(path))
        case .file(let entry):
            let (symbol,color) = WorkspaceFileRow.symbol(for:entry)
            let path = entry.path as NSString
            let row = WorkspaceFileRow(title:path.lastPathComponent,symbol:symbol,color:color,
                detail:entry.originalPath.map { $0+" → "+entry.path } ?? entry.path,
                directory:path.deletingLastPathComponent,change:entry.change.title(using:terms))
            return .init(id:.file(entry.path,entry.group,nil),content:AnyView(row),
                url:url(entry.path),group:entry.group,diff:snapshot.map { .git(directory:directory,snapshot:$0,entry:entry) })
        }
    }
}
