import SwiftUI

enum WorkspaceDiffTarget {
    case git(directory:String,snapshot:GitWorkspaceStatus,entry:GitWorkspaceStatus.Entry)
    case turn(directory:URL?,edits:[FileEditSummary],path:String)

    func open(from anchor:NSView,rect:NSRect) {WorkspaceDiffPopover.show(self,from:anchor,rect:rect)}
}

final class WorkspaceDiffPopover:NSViewController,NSPopoverDelegate,NSTextViewDelegate {
    private struct FileKey:Equatable {let path:String, group:GitWorkspaceStatus.Group?}
    private enum Row {
        case heading(GitWorkspaceStatus.Group), git(GitWorkspaceStatus.Entry), turn(FileEditSummary)
        var key:FileKey? {
            switch self {
            case .heading:return nil
            case .git(let entry):return FileKey(path:entry.path,group:entry.group)
            case .turn(let edit):return FileKey(path:edit.path,group:nil)
            }
        }
    }

    private static var presented:AnchoredPopover?
    private static var prefersSplit = false
    static func show(_ target:WorkspaceDiffTarget,from anchor:NSView,rect:NSRect) {
        guard let window = anchor.window,window.isVisible else {return}
        presented?.close()
        let popover = AnchoredPopover()
        let controller = WorkspaceDiffPopover(nibName:nil,bundle:nil)
        controller.anchor = anchor; controller.sourceWindow = window; controller.popover = popover
        if let available = PanelPresentation.screen(for:window)?.visibleFrame {
            controller.preferredContentSize = NSSize(width:min(820,available.width-48),height:min(430,available.height-48))
        } else {controller.preferredContentSize = NSSize(width:820,height:430)}
        popover.delegate = controller; popover.contentViewController = controller
        popover.contentSize = controller.preferredContentSize
        popover.behavior = .transient; popover.animates = DisclosureMotion.enabled
        _ = controller.view
        controller.present(target)
        presented = popover
        popover.show(relativeTo:rect,of:anchor,preferredEdge:.maxY)
        if popover.isShown {
            controller.dismissal.start(for:popover)
            NotificationCenter.default.addObserver(controller,selector:#selector(sourceClosed),
                name:NSWindow.willCloseNotification,object:window)
        } else {
            controller.releaseSource()
            presented = nil
        }
    }
    private static var visibleController:WorkspaceDiffPopover? {
        guard let presented,presented.isShown else {return nil}
        return presented.contentViewController as? WorkspaceDiffPopover
    }
    static func isShown(in window:NSWindow) -> Bool {visibleController?.sourceWindow === window}
    static func close(in window:NSWindow) {if isShown(in:window) {presented?.close()}}
    static func close(anchoredTo anchor:NSView) {if visibleController?.anchor === anchor {presented?.close()}}
    static func contains(_ point:NSPoint,anchoredTo anchor:NSView) -> Bool {
        guard let controller = visibleController,controller.anchor === anchor else {return false}
        return controller.view.window?.frame.contains(point) == true
    }

    private weak var anchor:NSView?, sourceWindow:NSWindow?, popover:AnchoredPopover?
    private let dismissal = PopoverDismissal()
    private let files = NSPopUpButton()
    private let operations = NSPopUpButton()
    private let scroll = WorkspaceDiffPane(), right = WorkspaceDiffPane()
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var message: String?
    private var counts = NSAttributedString(string: "")
    private var splitComparison = WorkspaceDiffPopover.prefersSplit
    private var expandedContext = Set<Int>(), aligningScroll = false
    private var rows = [Row](), selected:FileKey?, operationIndex = 0
    private var gitEntries = [GitWorkspaceStatus.Entry]()
    private var initialHead = false
    private var directory:URL?, terms:GitTerminology = .localized
    private var monitor:GitWorkspaceMonitor?, request:GitWorkspaceRequest?
    private var patch:WorkspaceDiffPatch?, hunks = [NSRange](), activeHunk:Int?

    override func loadView() {
        host.sizingOptions = []; host.setFrameSize(preferredContentSize)
        files.target = self; files.action = #selector(changeFile)
        files.autoenablesItems = false; files.controlSize = .small
        files.font = .systemFont(ofSize:NSFont.systemFontSize(for:.small))
        files.setAccessibilityLabel(L10n.text(.workspace,"workspaceDiff.files"))
        files.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        files.cell?.lineBreakMode = .byTruncatingMiddle
        operations.target = self; operations.action = #selector(changeOperation)
        operations.controlSize = .small
        operations.setAccessibilityLabel(L10n.text(.workspace,"workspaceDiff.operations"))
        operations.setContentCompressionResistancePriority(.required,for:.horizontal)
        for (pane,key) in [(scroll,"workspaceDiff.before"),(right,"workspaceDiff.after")] {
            pane.code.delegate = self
            pane.code.setAccessibilityLabel(L10n.text(.workspace,key))
            NotificationCenter.default.addObserver(self,selector:#selector(scrollBoundsChanged(_:)),
                name:NSView.boundsDidChangeNotification,object:pane.contentView)
        }
        view = host
        updateActionButtons()
    }

    private func action(_ key: String, _ symbol: String, enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: symbol).frame(width: 18, height: 18) }
            .buttonStyle(.plain).disabled(!enabled).accessibilityLabel(L10n.text(.workspace,"workspaceDiff."+key))
            .help(L10n.text(.workspace,"workspaceDiff."+key))
    }

    private func updateActionButtons() {
        let split = Binding(get: { [weak self] in self?.splitComparison ?? false }, set: { [weak self] value in
            guard let self, value != splitComparison else { return }
            splitComparison = value; Self.prefersSplit = value
            renderReview(preservingPosition:true,resetHorizontal:true)
        })
        host.rootView = AnyView(VStack(spacing: 0) {
            HStack(spacing: 8) {
                NativeControl(view: files).frame(minWidth: 55, maxWidth: .infinity)
                HStack(spacing: 2) {
                    action("previous","chevron.up",enabled: !hunks.isEmpty) { [weak self] in self?.goToChange(previous:true) }
                    action("next","chevron.down",enabled: !hunks.isEmpty) { [weak self] in self?.goToChange(previous:false) }
                    action("copy","doc.on.doc",enabled: patch?.binary == false) { [weak self] in self?.copyPatch() }
                }
                if counts.length > 0 { Text(AttributedString(counts)).fixedSize() }
                if !operations.isHidden { NativeControl(view: operations).fixedSize() }
                Picker(L10n.text(.workspace,"workspaceDiff.layout"), selection: split) {
                    Text(L10n.text(.workspace,"workspaceDiff.inline")).tag(false)
                    Text(L10n.text(.workspace,"workspaceDiff.sideBySide")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if monitor != nil { action("refresh","arrow.clockwise",enabled: request == nil) { [weak self] in self?.monitor?.refresh() } }
            }.controlSize(.small).padding(.horizontal,10).padding(.vertical,8)
            Divider()
            if let message { Text(message).foregroundStyle(.secondary).textSelection(.enabled).padding(20).frame(maxWidth:.infinity,maxHeight:.infinity) }
            else {
                HStack(spacing: 1) {
                    FlexibleNativeControl(view: scroll)
                    if splitComparison { FlexibleNativeControl(view: right) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.modifier(PetAccentTint()))
    }

    private func present(_ target:WorkspaceDiffTarget) {
        let key:FileKey
        switch target {
        case .git(let path,let snapshot,let entry):
            directory = URL(fileURLWithPath:snapshot.root,isDirectory:true)
            terms = PetPreferences.shared.gitTerminology
            key = FileKey(path:entry.path,group:entry.group)
            setGitRows(snapshot)
            let feed = GitWorkspaceMonitor.directory(path); monitor = feed
            if feed.hasBaseline,feed.failure == nil {setGitRows(feed.repositories.first {$0.root == snapshot.root}?.status)}
            feed.attach(self) { [weak self,weak feed] _,_ in
                guard let self,let feed,self.monitor === feed,!feed.loading else {return}
                self.refreshGit(from:feed)
            }
        case .turn(let directory,let edits,let path):
            self.directory = directory
            key = FileKey(path:path,group:nil)
            rows = edits.map(Row.turn)
        }
        select(key)
    }

    @discardableResult private func setGitRows(_ snapshot:GitWorkspaceStatus?) -> Bool {
        initialHead = snapshot?.initial == true
        let entries = snapshot?.entries ?? []
        guard entries != gitEntries else {return false}
        gitEntries = entries
        rows = GitWorkspaceStatus.Group.allCases.flatMap {group -> [Row] in
            let groupEntries = entries.filter {$0.group == group}
            return groupEntries.isEmpty ? [] : [.heading(group)]+groupEntries.map(Row.git)
        }
        return true
    }
    private func refreshGit(from monitor:GitWorkspaceMonitor) {
        let repository = monitor.repositories.first {$0.root == directory?.path}
        if let failure = monitor.failure ?? repository?.failure {
            request?.cancel(); request = nil
            showMessage(failure)
            return
        }
        if setGitRows(repository?.status) {reloadFiles()}
        loadSelection(preservingPosition:true)
    }
    private func select(_ key:FileKey) {
        selected = key; operationIndex = 0
        reloadFiles(); loadSelection(preservingPosition:false)
    }
    private func reloadFiles() {
        files.removeAllItems()
        for row in rows {
            switch row {
            case .heading(let group):
                let heading = NSMenuItem(title:terms.text(group.titleKey),action:nil,keyEquivalent:"")
                heading.isEnabled = false
                files.menu?.addItem(heading)
            case .git(let entry):addFile(entry.path)
            case .turn(let edit):addFile(edit.path)
            }
        }
        guard let selected else {return}
        if let index = rows.firstIndex(where:{$0.key == selected}) {
            files.selectItem(at:index)
        } else {
            addFile(selected.path)
            files.lastItem?.isEnabled = false
            files.selectItem(at:files.numberOfItems-1)
        }
    }
    private func addFile(_ path:String) {
        let file = path as NSString
        let parent = (file.deletingLastPathComponent as NSString).lastPathComponent
        let title = file.lastPathComponent+(parent.isEmpty ? "" : " · "+parent)
        let item = NSMenuItem(title:title,action:nil,keyEquivalent:"")
        item.toolTip = path
        files.menu?.addItem(item)
    }
    @objc private func changeFile() {
        guard rows.indices.contains(files.indexOfSelectedItem),let key = rows[files.indexOfSelectedItem].key,key != selected else {return}
        selected = key; operationIndex = 0
        loadSelection(preservingPosition:false)
    }
    private func loadSelection(preservingPosition:Bool) {
        request?.cancel(); request = nil
        guard let selected else {return}
        operations.isHidden = true
        let comparison:String
        if let group = selected.group {
            comparison = terms.text("workspaceDiff.comparison."+(group == .staged && initialHead ? "initial" : group.diffKey))
        } else {comparison = L10n.text(.workspace,"workspaceDiff.turnComparison")}
        files.toolTip = selected.path+"\n"+comparison
        files.setAccessibilityHelp(comparison)
        guard let group = selected.group else {
            if case .turn(let edit)? = rows.first(where:{$0.key == selected}) {showTurnPatch(edit)}
            return
        }
        guard case .git(let entry)? = rows.first(where:{$0.key == selected}),let directory else {
            showMessage(terms.text("workspaceDiff.clean")); return
        }
        if !preservingPosition || patch == nil {showMessage(L10n.text(.workspace,"workspaceDiff.loading"))}
        let query = GitWorkspaceRequest(); request = query
        updateActionButtons()
        query.startDiff(root:directory.path,entry:entry) { [weak self,weak query] result in
            guard let self,let query,self.request === query else {return}
            self.request = nil
            defer {self.updateActionButtons()}
            switch result {
            case .success(let patch):
                if patch.text.isEmpty {
                    let key = group == .conflicted ? "workspaceDiff.conflicted" : "workspaceDiff.clean"
                    self.showMessage(self.terms.text(key))
                } else {self.showPatch(patch,preservingPosition:preservingPosition)}
            case .failure(let error):self.showMessage(error.localizedDescription)
            }
        }
    }
    private func showTurnPatch(_ edit:FileEditSummary) {
        let patches = edit.patches ?? []
        if patches.count > 1 {
            operations.removeAllItems()
            operations.addItems(withTitles:patches.indices.map {L10n.format(.workspace,"workspaceDiff.operation",String($0+1))})
            operations.selectItem(at:operationIndex); operations.isHidden = false
        }
        guard patches.indices.contains(operationIndex) else {showMessage(L10n.text(.workspace,"workspaceDiff.unrecorded")); return}
        let change = patches[operationIndex]
        do {
            if change.exceedsLimit {showMessage(L10n.text(.workspace,"workspaceDiff.tooLarge"))}
            else if let patch = try WorkspaceDiffPatch(edit:change,path:edit.path,directory:directory),!patch.text.isEmpty {
                showPatch(patch,preservingPosition:false)
            } else {showMessage(L10n.text(.workspace,"workspaceDiff.unrecorded"))}
        } catch {showMessage(error.localizedDescription)}
    }

    private func showMessage(_ text:String) {
        message = text
        patch = nil; hunks = []; activeHunk = nil; expandedContext = []
        counts = NSAttributedString(string: "")
        scroll.clear(); right.clear()
        updateActionButtons()
    }
    private func showPatch(_ value:WorkspaceDiffPatch,preservingPosition:Bool) {
        if preservingPosition,patch?.text == value.text {return}
        patch = value; expandedContext = []; activeHunk = nil
        var lines = FileEditSummary.Lines(added:0,removed:0)
        for line in value.lines {
            if line.kind == .addition {lines.added += 1}
            if line.kind == .deletion {lines.removed += 1}
        }
        counts = lines.added == 0 && lines.removed == 0 ? NSAttributedString(string: "") : FileEditRendering.counts(lines,font:.systemFont(ofSize:11))
        renderReview(preservingPosition:preservingPosition)
    }

    private func renderReview(preservingPosition:Bool,resetHorizontal:Bool = false) {
        guard let patch,let selected else {return}
        defer {updateActionButtons()}
        let origin = preservingPosition ? scroll.contentView.bounds.origin : .zero
        let rightOrigin = preservingPosition ? right.contentView.bounds.origin : .zero
        let review = WorkspaceDiffReview(patch:patch,expanded:expandedContext)
        message = nil
        if review.rows.isEmpty {
            message = patch.binary ? terms.text("workspaceDiff.binary") : L10n.text(.workspace,"workspaceDiff.noText")
            hunks = []; scroll.clear(); right.clear()
            return
        }
        let primarySide:WorkspaceDiffSide = splitComparison ? .before : .inline
        let primary = WorkspaceDiffDocument(review,side:primarySide,path:selected.path)
        aligningScroll = true
        defer {aligningScroll = false}
        scroll.autohidesScrollers = !splitComparison
        right.autohidesScrollers = !splitComparison
        scroll.code.setAccessibilityLabel(L10n.text(.workspace,splitComparison ? "workspaceDiff.before" : "workspaceDiff.title"))
        if splitComparison {
            right.show(WorkspaceDiffDocument(review,side:.after,path:selected.path))
        } else {right.clear()}
        scroll.show(primary); hunks = primary.changes
        updateActionButtons(); host.layoutSubtreeIfNeeded()
        let reset = !preservingPosition || resetHorizontal
        scroll.scroll(to:origin,resetHorizontal:reset)
        if splitComparison {right.scroll(to:NSPoint(x:rightOrigin.x,y:scroll.contentView.bounds.minY),resetHorizontal:reset)}
    }

    @objc private func scrollBoundsChanged(_ note:Notification) {
        scroll.redrawRuler(); right.redrawRuler()
        guard splitComparison,!aligningScroll,let source = note.object as? NSClipView else {return}
        let target = source === scroll.contentView ? right : scroll
        let bounds = target.contentView.bounds
        guard abs(bounds.minY-source.bounds.minY) > 0.5 else {return}
        aligningScroll = true
        target.scroll(to:NSPoint(x:bounds.minX,y:source.bounds.minY))
        aligningScroll = false
    }
    func textView(_ textView:NSTextView,clickedOnLink link:Any,at charIndex:Int) -> Bool {
        let prefix = "bailong-diff-context:"
        let value = (link as? URL)?.absoluteString ?? (link as? String) ?? ""
        guard value.hasPrefix(prefix),let id = Int(value.dropFirst(prefix.count)) else {return false}
        if expandedContext.remove(id) == nil {expandedContext.insert(id)}
        renderReview(preservingPosition:true)
        return true
    }
    @objc private func changeOperation() {
        operationIndex = operations.indexOfSelectedItem
        loadSelection(preservingPosition:false)
    }
    private func goToChange(previous:Bool) {
        guard !hunks.isEmpty else {return}
        let index = activeHunk.map {($0+(previous ? -1 : 1)+hunks.count)%hunks.count} ?? (previous ? hunks.count-1 : 0)
        activeHunk = index
        scroll.code.setSelectedRange(hunks[index]); scroll.code.scrollRangeToVisible(hunks[index])
        view.window?.makeFirstResponder(scroll.code)
    }
    @objc private func copyPatch() {
        guard let patch,!patch.binary else {return}
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(patch.text,forType:.string)
    }

    override func cancelOperation(_ sender:Any?) {popover?.close()}
    @objc private func sourceClosed() {popover?.close()}
    func popoverDidClose(_ notification:Notification) {
        releaseSource()
        if Self.presented === notification.object as? AnchoredPopover {Self.presented = nil}
    }
    private func releaseSource() {
        dismissal.stop()
        NotificationCenter.default.removeObserver(self,name:NSWindow.willCloseNotification,object:sourceWindow)
        request?.cancel(); request = nil
        monitor?.detach(self); monitor = nil
    }
}

private extension GitWorkspaceStatus.Group {
    var diffKey:String {
        switch self {
        case .staged:return "staged"
        case .unstaged:return "unstaged"
        case .untracked:return "untracked"
        case .conflicted:return "conflicted"
        }
    }
}
