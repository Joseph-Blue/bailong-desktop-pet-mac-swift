import SwiftUI

struct WorkspaceFileItem: Identifiable {
    enum ID: Hashable {
        case file(String, GitWorkspaceStatus.Group?, String?)
        case group(GitWorkspaceStatus.Group)
        case stash(String), subject(String), loading, operation
    }
    let id: ID
    let content: AnyView
    var url: URL? = nil
    var group: GitWorkspaceStatus.Group? = nil
    var diff: WorkspaceDiffTarget? = nil

    static let minimumHeight: CGFloat = 26
    var row: some View {
        content.fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: Self.minimumHeight, alignment: .leading)
    }
}

private struct FileRowBounds: PreferenceKey {
    static let defaultValue: [WorkspaceFileItem.ID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [WorkspaceFileItem.ID: Anchor<CGRect>], nextValue: () -> [WorkspaceFileItem.ID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// SwiftUI has no deep-click gesture on macOS 14. Resolve the pressed SwiftUI row in the hosting window.
private struct FilePressureMenu: NSViewRepresentable {
    let canOpen: (CGPoint) -> Bool
    let menuAt: (CGPoint) -> NSMenu?
    final class AnchorView: NSView {
        var canOpen: (CGPoint) -> Bool = { _ in false }
        var menuAt: (CGPoint) -> NSMenu? = { _ in nil }
        private weak var installed: NSView?
        private lazy var pressure = WorkspaceFileForceClick(target:self, action:#selector(openMenu))
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installed?.removeGestureRecognizer(pressure)
            installed = window?.contentView
            pressure.canOpenMenu = { [weak self] event in
                guard let self else { return false }
                let point = convert(event.locationInWindow, from:nil)
                return visibleRect.contains(point) && canOpen(point)
            }
            installed?.addGestureRecognizer(pressure)
        }
        @objc private func openMenu() {
            guard let event = pressure.mouseDownEvent, let menu = menuAt(convert(event.locationInWindow, from:nil)) else { return }
            NSMenu.popUpContextMenu(menu, with:event, for:self)
        }
    }
    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) { view.canOpen = canOpen; view.menuAt = menuAt }
}

struct WorkspaceFileList: View {
    let items: [WorkspaceFileItem]
    let height: CGFloat
    let title: String
    let onDiff: (WorkspaceDiffTarget) -> Void
    @ViewState private var selection: WorkspaceFileItem.ID?
    init(items: [WorkspaceFileItem], width: CGFloat, maximumHeight: CGFloat, title: String,
         onDiff: @escaping (WorkspaceDiffTarget) -> Void) {
        self.items = items
        self.title = title
        self.onDiff = onDiff
        if CGFloat(items.count) * WorkspaceFileItem.minimumHeight >= maximumHeight {
            height = maximumHeight
        } else {
            let scrollbar = NSScroller.preferredScrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            let rows = VStack(spacing: 0) { ForEach(items) { $0.row } }
                .frame(width: width - scrollbar)
            height = min(maximumHeight, ceil(NSHostingView(rootView: rows).fittingSize.height))
        }
    }
    private func paths(_ group: GitWorkspaceStatus.Group? = nil) -> [String] {
        items.compactMap { group == nil || $0.group == group ? $0.url?.path : nil }
    }
    private func menu(_ item: WorkspaceFileItem) -> NSMenu? {
        guard item.url != nil || item.group != nil else { return nil }
        return WorkspaceFileMenu.make(path:item.url?.path, reveal:item.url.map { url in { WorkspaceFileMenu.reveal(url) } },
            diff:item.diff.map { target in { onDiff(target) } }, groupPaths:item.group.map { group in { paths(group) } }) { paths() }
    }
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            List(selection: $selection) {
                ForEach(items) { item in
                    item.row.contentShape(Rectangle()).tag(item.id)
                        .selectionDisabled(item.url == nil)
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                        .anchorPreference(key: FileRowBounds.self, value: .bounds) { [item.id:$0] }
                        .contextMenu {
                            if item.url != nil || item.group != nil {
                                if let target = item.diff {
                                    Button { onDiff(target) } label: { Label(L10n.text(.workspace,"workspaceDiff.open"),systemImage:"doc.text.magnifyingglass") }
                                    Divider()
                                }
                                if let url = item.url {
                                    Button { WorkspaceFileMenu.reveal(url) } label: {
                                        Label { Text(L10n.text(.workspace,"workspaceFileActions.make.menuItem")) } icon: { Image(nsImage:AppIcons.finder) }
                                    }
                                    Button { WorkspaceFileMenu.copyFilePaths([url.path]) } label: { Label(L10n.text(.workspace,"workspaceFileActions.make.menuItem.2"),systemImage:"doc.on.doc") }
                                    Divider()
                                }
                                if let group = item.group {
                                    Button { WorkspaceFileMenu.copyFilePaths(paths(group)) } label: { Label(L10n.text(.workspace,"workspaceFileActions.make.menuItem.3"),systemImage:"doc.on.clipboard") }
                                }
                                Button { WorkspaceFileMenu.copyFilePaths(paths()) } label: { Label(L10n.text(.workspace,"workspaceFileActions.make.menuItem.4"),systemImage:"list.bullet.clipboard") }
                            }
                        }
                        .simultaneousGesture(TapGesture(count:2).onEnded { if let url = item.url { WorkspaceFileMenu.reveal(url) } })
                }
            }.listStyle(.plain).contentMargins(.vertical, 0, for: .scrollContent)
                .petAccentTint().environment(\.defaultMinListRowHeight, 0).scrollContentBackground(.hidden)
                .accessibilityLabel(title).frame(minHeight:0, idealHeight:height, maxHeight:height, alignment:.top)
                .overlayPreferenceValue(FileRowBounds.self) { anchors in
                    GeometryReader { proxy in
                        let rects = anchors.mapValues { proxy[$0] }
                        let hitItem: (CGPoint) -> WorkspaceFileItem? = { point in
                            guard let id = rects.first(where: { $0.value.contains(point) })?.key else { return nil }
                            return items.first { $0.id == id }
                        }
                        FilePressureMenu(canOpen: { point in
                            guard let item = hitItem(point) else { return false }
                            return item.url != nil || item.group != nil
                        }) { point in
                            guard let item = hitItem(point) else { return nil }
                            if item.url != nil { selection = item.id }
                            return menu(item)
                        }.allowsHitTesting(false)
                    }
                }
            if items.contains(where: { $0.diff != nil }) {
                let target = items.first(where: { $0.id == selection })?.diff
                Button(L10n.text(.workspace,"workspaceDiff.open")) { if let target { onDiff(target) } }
                    .disabled(target == nil).controlSize(.small)
            }
        }
    }
}

struct WorkspaceFileRow: View {
    let title: String, symbol: String, color: NSColor, detail: String
    var lines: FileEditSummary.Lines?
    var countWidths: (added: CGFloat, removed: CGFloat)?
    var directory: String?
    var change: String?
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13,weight: .semibold)).foregroundStyle(Color(nsColor: color)).frame(width: 16)
            Text(title).font(.system(size: 12,weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if let directory, !directory.isEmpty {
                Text(directory).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let change { Text(change).font(.system(size: 11)).foregroundStyle(Color(nsColor: color)).fixedSize() }
            if let countWidths {
                if let lines {
                    Text(verbatim: "+\(lines.added)").font(Font(Self.countFont))
                        .foregroundStyle(Color(nsColor: StatusTextColor.green)).fixedSize()
                        .frame(width: countWidths.added,alignment: .trailing)
                    Text(verbatim: "-\(lines.removed)").font(Font(Self.countFont))
                        .foregroundStyle(Color(nsColor: StatusTextColor.red)).fixedSize()
                        .frame(width: countWidths.removed,alignment: .trailing)
                } else {
                    Text(L10n.text(.workspace,"workspaceFileList.count")).font(.system(size:12,design:.monospaced))
                        .foregroundStyle(.secondary).frame(width: countWidths.added+8+countWidths.removed,alignment:.trailing)
                }
            }
        }.padding(.leading,4).padding(.trailing,6)
            .help(detail).accessibilityElement(children:.combine)
    }
    static let countFont = NSFont.monospacedSystemFont(ofSize:12,weight:.semibold)
    static func symbol(for entry:GitWorkspaceStatus.Entry) -> (String,NSColor) {
        if entry.group == .conflicted {return ("exclamationmark.triangle",StatusTextColor.red)}
        switch entry.change {
        case .added:return ("plus.circle",StatusTextColor.green)
        case .deleted:return ("minus.circle",StatusTextColor.red)
        case .renamed:return ("arrow.right",StatusTextColor.blue)
        case .copied:return ("doc.on.doc",StatusTextColor.teal)
        case .typeChanged,.submoduleCommit,.submoduleDirty,.submoduleCommitAndDirty,.stagedGitlink:return ("square.stack.3d.up",StatusTextColor.purple)
        default:return ("pencil",StatusTextColor.orange)
        }
    }
}

final class TurnFileEditsDetails:NSViewController {
    private let edits:[FileEditSummary],directory:String
    var onDiff:(WorkspaceDiffTarget) -> Void = {_ in}
    private let countWidths:(added:CGFloat,removed:CGFloat)
    private let repeatedNames:Set<String>
    init(edits:[FileEditSummary],directory:String) {
        self.edits = edits; self.directory = directory
        let lines = edits.compactMap(\.lines)
        let minimum = ceil((L10n.text(.workspace,"workspaceFileList.count") as NSString).size(withAttributes:[.font:WorkspaceFileRow.countFont]).width/2)
        countWidths = (max(minimum,ceil(lines.map {FileEditRendering.count($0.added,added:true,font:WorkspaceFileRow.countFont).size().width}.max() ?? 0)),max(minimum,ceil(lines.map {FileEditRendering.count($0.removed,added:false,font:WorkspaceFileRow.countFont).size().width}.max() ?? 0)))
        repeatedNames = Set(Dictionary(grouping:edits,by:{($0.path as NSString).lastPathComponent}).filter {$0.value.count > 1}.keys)
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func loadView() {
        let base = directory.isEmpty ? nil : URL(fileURLWithPath:directory,isDirectory:true)
        let items = edits.map { edit in
            let name = (edit.path as NSString).lastPathComponent
            let row = WorkspaceFileRow(title: repeatedNames.contains(name) ? edit.path : name,
                symbol:"doc",color:.secondaryLabelColor,detail:edit.path,lines:edit.lines,countWidths:countWidths)
            return WorkspaceFileItem(id:.file(edit.path,nil,nil),content:AnyView(row),
                url:URL(fileURLWithPath:edit.path,relativeTo:base).standardizedFileURL,
                diff:.turn(directory:base,edits:edits,path:edit.path))
        }
        let list = WorkspaceFileList(items:items,width:424,maximumHeight:340,
            title:L10n.text(.workspace,"workspaceFileList.loadView.text"),onDiff:onDiff)
        let host = NSHostingView(rootView:list.padding(8).frame(width:440).modifier(PetTheme()))
        preferredContentSize = host.fittingSize; host.setFrameSize(preferredContentSize); view = host
    }
}
