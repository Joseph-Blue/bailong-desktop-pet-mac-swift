import SwiftUI

struct WorkspaceSummaryView: View {
    let repositories: [GitRepositoryState], selection: String?, snapshot: GitWorkspaceStatus?
    let failure: String?, needsFolderAccess: Bool, loading: Bool, style: GitStatusStyle, terms: GitTerminology
    let spaceStatuses: [HuggingFaceSpace:HuggingFaceSpace.Result]
    let fileList: WorkspaceFileList?
    let select: (String) -> Void, retry: () -> Void
    private let font = NSFont.systemFont(ofSize: 11)
    private let headingFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            metadata.fixedSize(horizontal:false, vertical:true).layoutPriority(1)
            if let fileList {
                Divider()
                fileList.id(selection)
            }
        }.font(.system(size: 11)).frame(maxWidth: .infinity,alignment: .leading)
    }
    private var metadata: some View {
        VStack(alignment:.leading,spacing:7) {
            if repositories.count > 1 {
                Picker(terms.text("gitWorkspace.selectRepository"), selection: Binding(get: { selection }, set: { if let root = $0 { select(root) } })) {
                    ForEach(repositories, id: \.root) { item in Text(item.summary(using: terms)).tag(Optional(item.root)) }
                }.petFormPicker().controlSize(.small)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                let kind = snapshot?.repositoryKind ?? .generic
                if kind != .generic { icon(kind) }
                icon(.generic)
                let title = snapshot?.title ?? terms.text("status.heading.2")
                Text(title).font(Font(headingFont)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                if needsFolderAccess { FolderPermissionSettingsButton() }
                if failure != nil {
                    Button(L10n.text(.workspace, loading ? "status.setLoading.heading" : "status.setLoading.heading.2"), action: retry).disabled(loading)
                        .fixedSize()
                }
                Button {
                    NSApp.sendAction(#selector(WorkspaceStatusSettingsAction.showWorkspaceStatusSettings(_:)), to: NSApp.delegate, from: nil)
                } label: { Image(systemName: "questionmark.circle").font(Font(headingFont)) }
                    .buttonStyle(.plain).alignSymbol(to: headingFont).accessibilityLabel(L10n.text(.workspace,"status.settings"))
                    .background(HoverHelpAnchor(message: L10n.text(.workspace,"status.settings")))
            }
            if let snapshot {
                if let failure { Text(failure).foregroundStyle(Color(nsColor: StatusTextColor.orange)).textSelection(.enabled) }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        caption("status.metadata.text")
                        let directory = URL(fileURLWithPath: snapshot.root)
                        Button { FinderFileReveal.openDirectory(directory) } label: {
                            Text((snapshot.root as NSString).abbreviatingWithTildeInPath)
                                .fixedSize(horizontal: false, vertical: true)
                        }.buttonStyle(.link).petAccentTint().help(snapshot.root)
                    }
                    GridRow { caption("status.metadata.text.2"); remote(snapshot).fixedSize(horizontal: false, vertical: true) }
                    if snapshot.upstream != nil {
                        GridRow {
                            caption("gitStatusText.repository.text")
                            SelectableTextBlock(value: GitStatusText.tracking(snapshot,font:font,style:style,terms:terms))
                        }
                    }
                    if let push = snapshot.pushTarget {
                        GridRow {
                            Text(GitStatusText.pushTitle(terms)).fixedSize(horizontal: true, vertical: false)
                            SelectableTextBlock(value: GitStatusText.push(push,font:font,style:style,terms:terms))
                        }
                    }
                }.padding(.vertical,4)
                let spaces = [snapshot.remoteSpace == snapshot.pushSpace ? nil : snapshot.remoteSpace,snapshot.pushSpace].compactMap { $0 }
                ForEach(spaces, id: \.self) { space in
                    Text(AttributedString(GitStatusText.spaceHeading(font:.systemFont(ofSize:11,weight:.semibold))))
                    SelectableTextBlock(value: GitStatusText.spaceDetail(spaceStatuses[space],font:font,space:spaces.count > 1 ? space : nil))
                }
                let states = GitStatusText.stateDetails(snapshot,font:font,terms:terms)
                if states.length > 0 { SelectableTextBlock(value: states) }
                if snapshot.clean { SelectableTextBlock(value: GitStatusText.cleanLabel(font:font,style:style,terms:terms)) }
            } else {
                Text(failure ?? (loading ? L10n.text(.workspace,"status.metadata.text.6") : terms.text("status.metadata.text.7"))).textSelection(.enabled)
            }
        }
    }

    private func caption(_ key: String) -> some View {
        Text(terms.text(key)).fixedSize(horizontal: true, vertical: false)
    }
    private func icon(_ kind: GitWorkspaceStatus.RepositoryKind) -> some View {
        Image(nsImage: GitIcons.repository(kind)).resizable().scaledToFit().frame(width: headingFont.pointSize, height: headingFont.pointSize)
            .alignSymbol(to: headingFont)
    }
    @ViewBuilder private func remote(_ snapshot: GitWorkspaceStatus) -> some View {
        if let url = snapshot.remoteWebURL {
            let name = [snapshot.remoteHost,snapshot.remoteRepository].compactMap { $0 }.joined(separator:"/")
            Link([snapshot.remoteName,name.isEmpty ? nil : name].compactMap { $0 }.joined(separator:" · "), destination:url).petAccentTint()
        } else if snapshot.remoteName == "." { Text(terms.text("status.metadata.text.3")) }
        else if let remote = snapshot.remoteName {
            Text(([remote]+[snapshot.remoteHost,snapshot.remoteRepository].compactMap { $0 }).joined(separator:" · ")).textSelection(.enabled)
        } else {
            Text(snapshot.remoteNames.isEmpty ? terms.text("status.metadata.text.4") : snapshot.remoteNames.joined(separator:"、")).textSelection(.enabled)
        }
    }
}
