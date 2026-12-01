import SwiftUI

struct ConversationListRow: Identifiable, Equatable {
    let id: String
    let title: String
    let kind: ConversationKind
    let snippet: String?
    let canSyncTitle: Bool

    init(_ conversation: Conversation, snippet: String?) {
        id = conversation.key
        title = conversation.title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        kind = conversation.kind
        self.snippet = snippet
        canSyncTitle = conversation.threadID != nil
    }
}

struct ConversationRowLabel: View {
    let row: ConversationListRow
    let query: String

    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for match in HistorySearch.ranges(in: text, query: query) {
            guard let range = Range(match, in: text), let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[start..<end].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
    }
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(highlighted(row.title)).lineLimit(1)
                Text(row.kind.title).font(.caption).foregroundStyle(.secondary)
                if let snippet = row.snippet {
                    Text(highlighted(snippet)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        } icon: {
            Image(systemName: row.kind.symbol)
        }
        .padding(.vertical, 3)
        .help([row.title, row.snippet].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}

final class HistorySidebarState: ObservableObject {
    @Published var rows = [ConversationListRow]()
    @Published var selection: String?
    @Published var query = ""
    @Published var readOnly = false
    @Published var canDelete = false
}

struct HistorySidebar: View {
    @ObservedObject var state: HistorySidebarState
    let select: (String) -> Void
    let revealMatch: () -> Void
    let rename: (String) -> Void
    let sync: (String) -> Void
    let delete: (String) -> Void

    var body: some View {
        PetSidebarList(items: state.rows, id: \.id, title: \.title, selection: state.selection, select: { key in
            if key == state.selection { revealMatch() } else { select(key) }
        }) { row in
            ConversationRowLabel(row: row, query: state.query)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu {
                    Button(L10n.text(.conversation, "chatWindow.conversationMenu.text")) { rename(row.id) }
                    Button(L10n.text(.conversation, "chatWindow.conversationMenu.text.2")) { sync(row.id) }.disabled(!row.canSyncTitle)
                    Divider()
                    Button(L10n.text(.conversation, "chatWindow.toolbar.label.4"), role: .destructive) { delete(row.id) }.disabled(state.readOnly)
                }
        }
        .overlay(alignment: .top) {
            if !state.query.isEmpty && state.rows.isEmpty {
                Text(L10n.text(.conversation, "chatWindow.noSearchResults")).foregroundStyle(.secondary).padding()
            }
        }
        .accessibilityLabel(state.query.isEmpty ? L10n.text(.conversation, "chatWindow.text")
                            : L10n.format(.conversation, "chatWindow.refreshList.text", String(state.rows.count)))
    }
}

struct HistoryWindowContent: View {
    let sidebar: HistorySidebar, detail: HistoryDetailView
    @ObservedObject var state: HistorySidebarState
    let search: NSSearchField
    let newChat: () -> Void, chooseFolder: () -> Void, openCodex: () -> Void, reveal: () -> Void, delete: () -> Void

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min:180,ideal:240,max:340)
        } detail: {
            detail.frame(minWidth:520)
                .toolbar {
                    ToolbarItemGroup(placement:.primaryAction) {
                        Button(action:newChat) { Label(L10n.text(.conversation,"chatWindow.toolbar.label.2"),systemImage:"square.and.pencil") }
                        Button(action:chooseFolder) { Label(L10n.text(.conversation,"chatWindow.toolbar.label.3"),systemImage:"folder") }
                    }
                    #if BAILONG_SDK_GLASS
                    if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement:.primaryAction) }
                    #endif
                    ToolbarItemGroup(placement:.primaryAction) {
                        Button(action:openCodex) {
                            Label { Text(ChatInputState.jumpToCodexTitle) } icon: { if let image = AppIcons.openAI { Image(nsImage:image) } }
                        }
                        Button(action:reveal) {
                            Label { Text(L10n.text(.conversation,"chatWindow.toolbar.label.5")) } icon: { Image(nsImage:AppIcons.finder) }
                        }
                    }
                    #if BAILONG_SDK_GLASS
                    if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement:.primaryAction) }
                    #endif
                    ToolbarItem(placement:.primaryAction) {
                        Button(action:delete) { Label(L10n.text(.conversation,"chatWindow.toolbar.label.4"),systemImage:"trash") }
                            .disabled(state.readOnly || !state.canDelete)
                    }
                    #if BAILONG_SDK_GLASS
                    if #available(macOS 26.0, *) { ToolbarSpacer(.flexible, placement:.primaryAction) }
                    #endif
                    ToolbarItem(placement:.primaryAction) {
                        NativeControl(view:search).frame(width:220)
                    }
                }
        }.modifier(PetTheme())
    }
}
